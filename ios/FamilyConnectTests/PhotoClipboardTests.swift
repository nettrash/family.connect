//
//  PhotoClipboardTests.swift
//  FamilyConnectTests
//
//  Verifies the iOS pasteboard payload and cache-only behavior.
//

#if os(iOS)
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import FamilyConnect

@MainActor
struct PhotoClipboardTests {
    @Test func publishesTheSelectedFullPhotoWithoutRequests() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = fixture.store
        let bytes = try #require(alphaImage(width: 24, height: 16).pngData())
        store.seed(TestImages.solid(width: 52, height: 34), id: 1, preview: false)
        store.seed(TestImages.solid(width: 6, height: 4), id: 2, preview: true)
        store.seed(bytes, id: 2, preview: false)

        #expect(await PhotoClipboard.copy(id: 2, from: store, to: fixture.board))
        #expect(fixture.board.numberOfItems == 1)
        #expect(fixture.board.data(forPasteboardType: UTType.png.identifier) == bytes)
        #expect(fixture.requestCount == 0)

        // A receiver asks for a file after the source cache has disappeared.
        store.forget(attachmentIDs: [1, 2])
        let provider = try #require(fixture.board.itemProviders.first)
        let received: Data = try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.png.identifier) { url, error in
                continuation.resume(with: Result {
                    guard let url else { throw error ?? CocoaError(.fileNoSuchFile) }
                    return try Data(contentsOf: url)
                })
            }
        }
        #expect(received == bytes)
        let image = try #require(UIImage(data: received)?.cgImage)
        #expect(image.width == 24 && image.height == 16)
        #expect(image.alphaInfo == .premultipliedLast || image.alphaInfo == .premultipliedFirst)
        #expect(fixture.requestCount == 0)
    }

    @Test func preservesTheClipboardWhenOnlyThePreviewIsCached() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.store.seed(TestImages.solid(width: 6, height: 4), id: 1, preview: true)

        #expect(await PhotoClipboard.copy(id: 1, from: fixture.store, to: fixture.board) == false)
        #expect(fixture.board.string == "Existing clipboard item")
        #expect(fixture.requestCount == 0)
    }

    @Test func preservesTheClipboardAfterTheFullFileIsEvicted() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = fixture.store
        store.seed(TestImages.solid(width: 24, height: 16), id: 1, preview: false)
        try FileManager.default.removeItem(at: store.originalURL(id: 1))
        try #require(store.isHot(id: 1, preview: false))

        #expect(await PhotoClipboard.copy(id: 1, from: store, to: fixture.board) == false)
        #expect(fixture.board.string == "Existing clipboard item")
        #expect(fixture.requestCount == 0)
    }

    @Test func preservesTheClipboardForCorruptOrAnimatedData() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let frame = try #require(alphaImage(width: 12, height: 8).cgImage)
        let gif = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(gif, UTType.gif.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(destination, frame, nil)
        CGImageDestinationAddImage(destination, frame, nil)
        try #require(CGImageDestinationFinalize(destination))

        for bytes in [Data([0xff, 0xd8, 0xff]), gif as Data] {
            try bytes.write(to: fixture.store.originalURL(id: 1))
            #expect(await PhotoClipboard.copy(id: 1, from: fixture.store, to: fixture.board) == false)
            #expect(fixture.board.string == "Existing clipboard item")
        }
        #expect(fixture.requestCount == 0)
    }

    @Test func availabilityTracksStaticAnimatedStaticAndCopyRechecksAtTapTime() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let frame = try #require(alphaImage(width: 12, height: 8).cgImage)
        let still = try #require(alphaImage(width: 12, height: 8).pngData())
        fixture.store.seed(still, id: 1, preview: false)
        #expect(await PhotoClipboard.availability(of: await fixture.store.cachedBytes(id: 1)) == .available)

        let gif = NSMutableData()
        let gifDestination = try #require(CGImageDestinationCreateWithData(gif, UTType.gif.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(gifDestination, frame, nil)
        CGImageDestinationAddImage(gifDestination, frame, nil)
        try #require(CGImageDestinationFinalize(gifDestination))
        try (gif as Data).write(to: fixture.store.originalURL(id: 1), options: .atomic)
        #expect(await PhotoClipboard.availability(of: await fixture.store.cachedBytes(id: 1)) == .animated)
        #expect(await !PhotoClipboard.copy(id: 1, from: fixture.store, to: fixture.board))
        #expect(fixture.board.string == "Existing clipboard item")

        try still.write(to: fixture.store.originalURL(id: 1), options: .atomic)
        #expect(await PhotoClipboard.availability(of: await fixture.store.cachedBytes(id: 1)) == .available)
        #expect(await PhotoClipboard.copy(id: 1, from: fixture.store, to: fixture.board))
        #expect(fixture.requestCount == 0)
    }

    @Test func staticMultiImageContainerIsNotTreatedAsAnimated() async throws {
        let frame = try #require(alphaImage(width: 12, height: 8).cgImage)
        let tiff = NSMutableData()
        let tiffDestination = try #require(CGImageDestinationCreateWithData(tiff, UTType.tiff.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(tiffDestination, frame, nil)
        CGImageDestinationAddImage(tiffDestination, frame, nil)
        try #require(CGImageDestinationFinalize(tiffDestination))
        #expect(await PhotoClipboard.availability(of: tiff as Data) == .available)
    }

    @Test func loadingFullImageIsCheckingUntilFetchSettles() async {
        #expect(await PhotoClipboard.availability(of: nil, isFetching: true) == .checking)
        #expect(await PhotoClipboard.availability(of: nil, isFetching: false) == .unavailable)
    }

    @Test func failedFullImageFetchBecomesUnavailableWithoutRetrying() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let version = fixture.store.version(id: 1)

        #expect(fixture.store.image(id: 1, preview: false) == nil)
        #expect(await PhotoClipboard.availability(id: 1, in: fixture.store) == .unavailable)
        #expect(!fixture.store.isFetching(id: 1, preview: false))
        #expect(fixture.store.version(id: 1) == version,
                "an unsettled failure must not bump the observable cache version")
        #expect(fixture.requestCount == 2,
                "the API client retries one transient 503, but availability must not start another fetch")
    }

    private func alphaImage(width: Int, height: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 1, y: 2, width: 5, height: 3))
        }
    }

    @MainActor
    private struct Fixture {
        let host: String
        let directory: URL
        let store: AttachmentStore
        let name: UIPasteboard.Name
        let board: UIPasteboard

        init() throws {
            let key = UUID().uuidString.lowercased()
            host = "photo-copy-\(key).test"
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("photo-copy-\(key)")
            name = UIPasteboard.Name("test.familyconnect.photo-copy.\(key)")
            board = try #require(UIPasteboard(name: name, create: true))
            let api = APIClient(serverURL: URL(string: "https://\(host)"), session: StubURLProtocol.makeSession())
            store = AttachmentStore(api: api, directory: directory)
            StubURLProtocol.register(host: host) { _ in .empty(503) }
            board.string = "Existing clipboard item"
        }

        var requestCount: Int { StubURLProtocol.requests(host: host).count }

        func cleanUp() {
            UIPasteboard.remove(withName: name)
            StubURLProtocol.unregister(host: host)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
#endif
