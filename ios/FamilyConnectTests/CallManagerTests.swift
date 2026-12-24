//
//  CallManagerTests.swift
//  FamilyConnectTests
//
//  The call state machine over fakes: a signalling sink that records
//  frames, a media client that never opens a microphone, and an optional
//  system bridge standing in for CallKit. Nothing here touches a socket.
//

import Foundation
import Testing
// For RTCVideoRenderer alone — the renderer fake below is two empty
// methods, no media stack involved.
import WebRTC
@testable import FamilyConnect

@MainActor
@Suite("Call manager")
struct CallManagerTests {

    // MARK: - Fakes

    @MainActor
    final class FakeSignaling: CallSignaling {
        var sent: [ClientFrame] = []
        var onEndSent: (() -> Void)?
        func sendCallFrame(_ frame: ClientFrame) async throws {
            sent.append(frame)
            if case .callEnd = frame { onEndSent?() }
        }
        /// `"<call id>:<reason>"` per call_end frame, in order.
        var ends: [String] {
            sent.compactMap {
                if case .callEnd(let id, let reason) = $0 { return "\(id):\(reason)" }
                return nil
            }
        }
    }

    @MainActor
    final class FakeMedia: CallMediaClient {
        weak var delegate: (any CallMediaClientDelegate)?
        var remote: [(sdp: String, isOffer: Bool)] = []
        var remoteCandidates: [IceCandidatePayload] = []
        var muted: Bool?
        var closed = false
        var recover: () -> (() -> Void)? = { nil }
        func ensureAudioRunning() -> (() -> Void)? { recover() }
        /// Emitted from inside createOffer/createAnswer, i.e. BEFORE the
        /// description has gone out — the buffering case.
        var candidatesDuringLocalDescription: [IceCandidatePayload] = []

        func createOffer() async throws -> String {
            for candidate in candidatesDuringLocalDescription {
                delegate?.mediaClient(self, didGatherLocalCandidate: candidate)
            }
            return "v=0 offer"
        }
        func createAnswer() async throws -> String {
            for candidate in candidatesDuringLocalDescription {
                delegate?.mediaClient(self, didGatherLocalCandidate: candidate)
            }
            return "v=0 answer"
        }
        func setRemoteDescription(sdp: String, isOffer: Bool) async throws {
            remote.append((sdp, isOffer))
        }
        func addRemoteCandidate(_ candidate: IceCandidatePayload) async throws {
            remoteCandidates.append(candidate)
        }
        func setMuted(_ muted: Bool) { self.muted = muted }
        /// Every route the manager asked for, in order.
        var speaker: [Bool] = []
        func setSpeaker(_ enabled: Bool) { speaker.append(enabled) }
        func close() { closed = true }

        // Video: every camera/renderer call recorded for assertions.
        var cameraEnabled: [Bool] = []
        var flips = 0
        /// true = a renderer attached, false = detached (nil).
        var localRenderers: [Bool] = []
        var remoteRenderers: [Bool] = []
        /// Whatever is attached right now — so a test can name it.
        var attachedLocal: (any RTCVideoRenderer)?
        var attachedRemote: (any RTCVideoRenderer)?
        /// Detaches this client refused because the named renderer was not the attached one.
        var refusedDetaches = 0
        func setCameraEnabled(_ enabled: Bool) { cameraEnabled.append(enabled) }
        func flipCamera() { flips += 1 }
        func setLocalVideoRenderer(_ renderer: (any RTCVideoRenderer)?) {
            localRenderers.append(renderer != nil)
            attachedLocal = renderer
        }
        func setRemoteVideoRenderer(_ renderer: (any RTCVideoRenderer)?) {
            remoteRenderers.append(renderer != nil)
            attachedRemote = renderer
        }
        func detachLocalVideoRenderer(_ renderer: any RTCVideoRenderer) -> Bool {
            guard let attachedLocal, attachedLocal === renderer else {
                refusedDetaches += 1
                return false
            }
            self.attachedLocal = nil
            localRenderers.append(false)
            return true
        }
        func detachRemoteVideoRenderer(_ renderer: any RTCVideoRenderer) -> Bool {
            guard let attachedRemote, attachedRemote === renderer else {
                refusedDetaches += 1
                return false
            }
            self.attachedRemote = nil
            remoteRenderers.append(false)
            return true
        }

        func emit(_ state: CallMediaConnectionState) {
            delegate?.mediaClient(self, connectionStateChanged: state)
        }
        func emitLocal(_ candidate: IceCandidatePayload) {
            delegate?.mediaClient(self, didGatherLocalCandidate: candidate)
        }
        func emitRemoteVideo(_ active: Bool) {
            delegate?.mediaClient(self, remoteVideoActiveChanged: active)
        }
    }

    /// The two-method RTCVideoRenderer, so renderer plumbing is testable
    /// without a Metal view.
    final class FakeRenderer: NSObject, RTCVideoRenderer {
        func setSize(_ size: CGSize) {}
        func renderFrame(_ frame: RTCVideoFrame?) {}
    }

    /// A camera prompt that hangs until the test answers it — the
    /// undetermined-TCC alert, which on a locked phone may never resolve.
    @MainActor
    final class CameraGate {
        private var continuation: CheckedContinuation<Bool, Never>?
        private(set) var asked = false
        func request() async -> Bool {
            asked = true
            return await withCheckedContinuation { continuation = $0 }
        }
        func resolve(_ granted: Bool) {
            continuation?.resume(returning: granted)
            continuation = nil
        }
    }

    /// Records the ringback's starts and stops as the manager asks for
    /// them — a stop with nothing ringing is the idempotent no-op it is
    /// in the real player and is NOT recorded, so `events` reads as the
    /// audible history.
    @MainActor
    final class FakeRingback: CallRingback {
        var events: [String] = []
        private(set) var isRinging = false
        var activations = 0
        var deactivations = 0
        var resets = 0
        /// Raw call counts, so the manager's own idempotency (one start
        /// per ring) is pinned as well as the audible history.
        var startCalls = 0
        var stopCalls = 0
        func start() {
            startCalls += 1
            guard !isRinging else { return }
            isRinging = true
            events.append("start")
        }
        func stop() {
            stopCalls += 1
            guard isRinging else { return }
            isRinging = false
            events.append("stop")
        }
        func audioSessionDidActivate() { activations += 1 }
        func audioSessionDidDeactivate() { deactivations += 1 }
        func callDidEnd() {
            resets += 1
            stop()
        }
    }

    @MainActor
    final class FakeBridge: CallSystemBridge {
        weak var manager: CallManager?
        var events: [String] = []
        /// The peer the system side was told about, per report — what it
        /// looks the contact link up by.
        var handles: [Int64?] = []
        func reportOutgoing(callID: UUID, peerUserID: Int64, peerName: String, isVideo: Bool) {
            handles.append(peerUserID)
            events.append(isVideo ? "outgoing:\(peerName):video" : "outgoing:\(peerName)")
        }
        func reportOutgoingConnecting(callID: UUID) { events.append("connecting") }
        func reportOutgoingConnected(callID: UUID) { events.append("connected") }
        func reportIncoming(callID: UUID, peerUserID: Int64?, peerName: String, hasVideo: Bool) {
            handles.append(peerUserID)
            events.append(hasVideo ? "incoming:\(peerName):video" : "incoming:\(peerName)")
        }
        func reportEnded(callID: UUID, reason: CallEndReason) { events.append("ended:\(reason.rawValue)") }
        /// When true the fake refuses every transaction, the way CallKit
        /// does when another app owns the system call or the provider has
        /// just been reset.
        var refusesTransactions = false
        var deferEnd = false
        var refusePendingEnd: (() -> Void)?

        func requestAnswer(callID: UUID, onRefused: @escaping () -> Void) {
            events.append("requestAnswer")
            if refusesTransactions {
                events.append("refused")
                onRefused()
                return
            }
            manager?.systemDidAnswer()
        }
        func requestEnd(callID: UUID, onRefused: @escaping () -> Void) {
            events.append("requestEnd")
            if deferEnd {
                refusePendingEnd = onRefused
                return
            }
            if refusesTransactions {
                events.append("refused")
                onRefused()
                return
            }
            manager?.systemDidEnd(callID: callID)
        }
    }

    @MainActor
    final class Harness {
        let manager = CallManager()
        let signaling = FakeSignaling()
        let media = FakeMedia()
        let ringback = FakeRingback()
        let cue = RingbackPlayerTests.FakeSink()
        let audioTimers = AudioTimers()
        var bridge: FakeBridge?
        var ensureConnectedCalls = 0
        var endedCalls = 0
        var phases: [CallManager.Phase] = []
        /// Continuations parked by `waitForEnd()`, resumed by `onEnded`.
        private var endWaiters: [CheckedContinuation<Void, Never>] = []
        /// The `video` handed to makeMediaClient, per creation.
        var mediaVideo: [Bool] = []

        init(bridge: Bool = false, microphone: Bool = true, camera: Bool = true) {
            manager.signaling = signaling
            manager.ringback = ringback
            manager.interruptionCue.sessionActive = { true }
            manager.interruptionCue.makeSink = { [cue] _ in cue }
            manager.makeMediaClient = { [weak self, media] _, video in
                self?.mediaVideo.append(video)
                return media
            }
            manager.iceServers = { [IceServerDTO(urls: ["stun:stun.example.com:3478"])] }
            manager.requestMicrophone = { microphone }
            manager.requestCamera = { camera }
            // Determined either way by default; tests for the undecided
            // grant override this with nil.
            manager.cameraGrantState = { camera }
            manager.resolvePeer = { _ in ("Anna", 3) }
            // No guard may fire inside a test body; the two guard tests set
            // their own. This used to be 5s, described as "long enough that
            // no guard fires under a loaded parallel run" — CI falsified that
            // sentence on its first run. On a 3-core hosted runner the
            // accept tests took 15.0s and 17.6s of wall time, so the
            // PRODUCT's ring guard fired mid-body, tore the call down under
            // the assertions, and acceptIncoming then no-op'd on its
            // `guard case .incoming` — the slower the machine, the likelier
            // the fixture sabotaged its own test. Nothing depends on this
            // default expiring: `.ended(.timeout)` is asserted only by
            // outgoingGuard and incomingGuard, which both lower it to 0.05.
            manager.ringTimeout = 600
            manager.guardSlack = 0
            manager.endedLinger = 0
            // Weak, not unowned: a guard clock can fire after a test has
            // let its harness go, and the manager's own Task keeps the
            // manager alive past the harness.
            manager.ensureConnected = { [weak self] in self?.ensureConnectedCalls += 1 }
            manager.onEnded = { [weak self] in
                guard let self else { return }
                self.endedCalls += 1
                let waiting = self.endWaiters
                self.endWaiters = []
                for continuation in waiting { continuation.resume() }
            }
            manager.onPhaseChange = { [weak self] in self?.phases.append($0) }
            if bridge {
                let b = FakeBridge()
                b.manager = manager
                manager.systemBridge = b
                self.bridge = b
            }
        }

        /// Let detached best-effort sends (call_end, call_ice) land.
        func drain() async {
            await manager.settle()
            for _ in 0..<4 { await Task.yield() }
        }

        /// Wait for a clock-driven transition without betting on how loaded
        /// the machine is: poll, bounded, rather than sleep a fixed time.
        ///
        /// The bound is still a WALL clock, so it is only honest for
        /// conditions that do not depend on a timer the main actor owes us.
        /// For an END, use `waitForEnd()` instead — see the note there.
        func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 5) async {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        /// Wait for the call to END, by the event rather than by a clock.
        ///
        /// `waitUntil` cannot do this job, and CI proved it: its deadline is
        /// wall time, which keeps advancing while the main actor is held by
        /// the ~680 other tests in this concurrently-run bundle, so the 5s
        /// budget is spent on contention rather than on the 50ms guard. The
        /// failure is then deterministic, not flaky — the poll's 20ms wake
        /// is enqueued AHEAD of the guard's 50ms wake, so when the actor
        /// frees the poll runs first, sees an expired deadline and gives up
        /// one scheduling slot before the guard would have satisfied it.
        /// (Measured: the guard fires ~1s after the bound expires.) Swapping
        /// Date for ContinuousClock fixes nothing — a monotonic clock
        /// advances through the stall too.
        ///
        /// Waiting on the event has no bound to blow, and is strictly
        /// stronger: a guard that never fires now hangs into the test's
        /// `.timeLimit` and FAILS, where the old poll quietly satisfied
        /// itself by timing out.
        func waitForEnd() async {
            guard endedCalls == 0 else { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                endWaiters.append(continuation)
            }
        }
    }

    private let candidateA = IceCandidatePayload(candidate: "candidate:a", sdpMid: "0", sdpMLineIndex: 0)
    private let candidateB = IceCandidatePayload(candidate: "candidate:b", sdpMid: "0", sdpMLineIndex: 0)
    private let remoteID = "6a1f0c3e-0000-4000-8000-000000000001"

    private func offer(id: String, from: Int64 = 9) -> ServerFrame {
        .callOffer(CallOfferPayload(callID: id, chatID: 42, fromUserID: from, sdp: "v=0 remote offer"))
    }

    // MARK: - Outgoing

    @Test("outgoing: offer, ringing, answer, candidates both ways, connected, hang up")
    func outgoingHappyPath() async throws {
        let h = Harness()
        h.media.candidatesDuringLocalDescription = [candidateA]

        #expect(h.manager.startCall(chatID: 42, peerUserID: 9))
        #expect(h.manager.phase == .outgoing(ringing: false))
        #expect(h.manager.direction == .outgoing)
        #expect(h.manager.peerName == "Anna")
        #expect(h.manager.peerAvatarVersion == 3)
        #expect(h.manager.chatID == 42)
        let id = try #require(h.manager.callID)
        #expect(UUID(uuidString: id) != nil)
        #expect(id == id.lowercased())

        await h.drain()
        #expect(h.ensureConnectedCalls == 1)
        // The offer FIRST, then the candidate gathered while it was being
        // built — buffered until the offer had gone out.
        #expect(h.signaling.sent.count == 2)
        #expect(h.signaling.sent[0] == .callOffer(callID: id, chatID: 42, sdp: "v=0 offer", video: false))
        #expect(h.signaling.sent[1] == .callIce(callID: id, candidate: candidateA))

        h.manager.handle(frame: .callRinging(callID: id))
        #expect(h.manager.phase == .outgoing(ringing: true))

        // A remote candidate BEFORE the answer is buffered, and applied
        // after the remote description, in order with the one after it.
        h.manager.handle(frame: .callIce(callID: id, candidate: candidateA))
        h.manager.handle(frame: .callAnswer(callID: id, sdp: "v=0 remote answer"))
        #expect(h.manager.phase == .connecting)
        h.manager.handle(frame: .callIce(callID: id, candidate: candidateB))
        await h.drain()
        #expect(h.media.remote.count == 1)
        #expect(h.media.remote.first?.sdp == "v=0 remote answer")
        #expect(h.media.remote.first?.isOffer == false)
        #expect(h.media.remoteCandidates == [candidateA, candidateB])

        // A candidate gathered mid-call goes straight out.
        h.media.emitLocal(candidateB)
        await h.drain()
        #expect(h.signaling.sent.contains(.callIce(callID: id, candidate: candidateB)))

        h.media.emit(.connected)
        guard case .active = h.manager.phase else {
            Issue.record("expected active, got \(h.manager.phase)")
            return
        }

        h.manager.toggleMute()
        #expect(h.media.muted == true)
        #expect(h.manager.isMuted)

        h.manager.hangUp()
        #expect(h.manager.phase == .ended(.hangup))
        #expect(h.media.closed)
        #expect(h.endedCalls == 1)
        await h.drain()
        #expect(h.signaling.ends == ["\(id):hangup"])
        #expect(h.manager.phase == .idle)
        #expect(h.manager.callID == nil)
        #expect(h.phases.first == .outgoing(ringing: false))
        #expect(h.phases.last == .idle)
    }

    // MARK: - Ringback

    @Test("ringback: sounds from call_ringing to the answer, and never again in that call")
    func ringbackFollowsRinging() async throws {
        let h = Harness()
        h.manager.startCall(chatID: 42, peerUserID: 9)
        let id = try #require(h.manager.callID)
        await h.drain()
        #expect(h.ringback.events.isEmpty, "placed, not yet ringing")
        h.manager.handle(frame: .callRinging(callID: id))
        #expect(h.ringback.events == ["start"])
        #expect(h.ringback.startCalls == 1)
        // A duplicate ringing frame is the same phase: no restart, not
        // even a second call into the player.
        h.manager.handle(frame: .callRinging(callID: id))
        #expect(h.ringback.events == ["start"])
        #expect(h.ringback.startCalls == 1)
        h.manager.handle(frame: .callAnswer(callID: id, sdp: "v=0 remote answer"))
        #expect(h.ringback.events == ["start", "stop"])
        await h.drain()
        h.media.emit(.connected)
        h.manager.hangUp()
        await h.drain()
        #expect(h.ringback.events == ["start", "stop"], "connected and ended: silent")
        #expect(h.ringback.startCalls == 1, "exactly one start for the whole call")
        #expect(h.ringback.resets >= 1, "the idle reset forgets the session")
    }

    @Test("the system side is told the peer's user id, outgoing and incoming")
    func systemHandlesAreUserIDs() async throws {
        let h = Harness(bridge: true)
        h.manager.startCall(chatID: 42, peerUserID: 9)
        #expect(h.bridge?.handles == [9])
        h.manager.hangUp()
        await h.drain()
        h.manager.handle(frame: offer(id: remoteID, from: 11))
        #expect(h.bridge?.handles == [9, 11])
    }

    @Test("ringback: the far side ringing is reported to the system as 'connecting'")
    func ringbackReportsConnecting() async throws {
        let h = Harness(bridge: true)
        h.manager.startCall(chatID: 42, peerUserID: 9)
        let id = try #require(h.manager.callID)
        await h.drain()
        #expect(h.bridge?.events == ["outgoing:Anna"])
        h.manager.handle(frame: .callRinging(callID: id))
        #expect(h.bridge?.events == ["outgoing:Anna", "connecting"])
    }

    @Test("ringback: cancelling, a remote decline or timeout, and a refusal all silence it")
    func ringbackStopsOnEveryExit() async throws {
        // Cancel from this side.
        do {
            let h = Harness()
            h.manager.startCall(chatID: 42, peerUserID: 9)
            let id = try #require(h.manager.callID)
            await h.drain()
            h.manager.handle(frame: .callRinging(callID: id))
            h.manager.hangUp()
            #expect(h.ringback.events == ["start", "stop"])
            await h.drain()
            #expect(h.ringback.events == ["start", "stop"], "the idle reset adds nothing")
        }
        // The far side's decline / the server's timeout.
        for wire in ["decline", "timeout"] {
            let h = Harness()
            h.manager.startCall(chatID: 42, peerUserID: 9)
            let id = try #require(h.manager.callID)
            await h.drain()
            h.manager.handle(frame: .callRinging(callID: id))
            h.manager.handle(frame: .callEnd(callID: id, reason: wire))
            #expect(h.ringback.events == ["start", "stop"], Comment(rawValue: wire))
        }
        // A refusal after ringing (a server race) still silences it; a
        // refusal BEFORE ringing never started it.
        do {
            let h = Harness()
            h.manager.startCall(chatID: 42, peerUserID: 9)
            let id = try #require(h.manager.callID)
            await h.drain()
            h.manager.handle(frame: .callRinging(callID: id))
            h.manager.handle(frame: .error(code: "peer_busy", message: "no", clientMsgID: nil, callID: id))
            #expect(h.ringback.events == ["start", "stop"])
        }
        do {
            let h = Harness()
            h.manager.startCall(chatID: 42, peerUserID: 9)
            let id = try #require(h.manager.callID)
            await h.drain()
            h.manager.handle(frame: .error(code: "peer_busy", message: "no", clientMsgID: nil, callID: id))
            #expect(h.ringback.events.isEmpty)
        }
    }

    @Test("ringback: an incoming call never rings back, whether answered or declined")
    func ringbackNeverIncoming() async throws {
        do {
            let h = Harness()
            h.manager.handle(frame: offer(id: remoteID))
            #expect(h.manager.phase == .incoming)
            h.manager.acceptIncoming()
            await h.drain()
            h.media.emit(.connected)
            h.manager.hangUp()
            await h.drain()
            #expect(h.ringback.events.isEmpty)
        }
        do {
            let h = Harness()
            h.manager.handle(frame: offer(id: remoteID))
            h.manager.declineIncoming()
            await h.drain()
            #expect(h.ringback.events.isEmpty)
        }
    }

    @Test("ringback: CallKit's activation and deactivation reach the player")
    func ringbackHearsTheSession() async throws {
        let h = Harness(bridge: true)
        h.manager.startCall(chatID: 42, peerUserID: 9)
        h.manager.systemDidActivateAudio()
        #expect(h.ringback.activations == 1)
        h.manager.systemDidDeactivateAudio()
        #expect(h.ringback.deactivations == 1)
    }

    @Test("outgoing: hanging up while it rings is a cancel")
    func outgoingCancel() async throws {
        let h = Harness()
        h.manager.startCall(chatID: 42, peerUserID: 9)
        let id = try #require(h.manager.callID)
        await h.drain()
        h.manager.handle(frame: .callRinging(callID: id))
        h.manager.hangUp()
        #expect(h.manager.phase == .ended(.cancel))
        await h.drain()
        #expect(h.signaling.ends == ["\(id):cancel"])
    }

    @Test("outgoing: a second call while one is live is refused locally")
    func busyLocally() async throws {
        let h = Harness()
        #expect(h.manager.startCall(chatID: 42, peerUserID: 9))
        let id = h.manager.callID
        #expect(!h.manager.startCall(chatID: 43, peerUserID: 10))
        #expect(h.manager.callID == id)
        await h.drain()
        #expect(h.signaling.sent.count == 1)
    }

    @Test("outgoing: the server's refusals end the call with their reason and write nothing")
    func serverRefusals() async throws {
        for (code, reason) in [("peer_busy", CallEndReason.busy), ("call_busy", .busy), ("peer_unreachable", .unreachable), ("calls_disabled", .unavailable), ("invalid_call", .unavailable), ("video_calls_disabled", .videoUnavailable)] {
            let h = Harness()
            h.manager.startCall(chatID: 42, peerUserID: 9)
            let id = try #require(h.manager.callID)
            await h.drain()
            h.manager.handle(frame: .error(code: code, message: "no", clientMsgID: nil, callID: id))
            #expect(h.manager.phase == .ended(reason), "\(code)")
            await h.drain()
            #expect(h.signaling.ends.isEmpty, "\(code): a refused offer has nothing to end")
        }
    }

    @Test("outgoing: the server's timeout / decline end the call")
    func remoteEnds() async throws {
        for (wire, reason) in [("timeout", CallEndReason.timeout), ("decline", .decline), ("failed", .failed), ("hangup", .hangup)] {
            let h = Harness()
            h.manager.startCall(chatID: 42, peerUserID: 9)
            let id = try #require(h.manager.callID)
            await h.drain()
            h.manager.handle(frame: .callEnd(callID: id, reason: wire))
            #expect(h.manager.phase == .ended(reason), Comment(rawValue: wire))
            #expect(h.media.closed)
            await h.drain()
            #expect(h.signaling.ends.isEmpty, "the other side ended it; nothing to send back")
        }
    }

    @Test("outgoing: the guard clock gives up on a server that never answers",
          .timeLimit(.minutes(1)))
    func outgoingGuard() async throws {
        let h = Harness()
        h.manager.ringTimeout = 0.05
        h.manager.startCall(chatID: 42, peerUserID: 9)
        await h.drain()
        await h.waitForEnd()
        #expect(h.manager.phase == .ended(.timeout) || h.manager.phase == .idle)
        #expect(h.endedCalls == 1)
        #expect(h.phases.contains(.ended(.timeout)))
    }

    @Test("outgoing: a media failure ends the call as failed and says so")
    func mediaFailure() async throws {
        let h = Harness()
        h.manager.startCall(chatID: 42, peerUserID: 9)
        let id = try #require(h.manager.callID)
        await h.drain()
        h.manager.handle(frame: .callAnswer(callID: id, sdp: "v=0 remote answer"))
        await h.drain()
        // A blip is not the end.
        h.media.emit(.disconnected)
        #expect(h.manager.phase == .connecting)
        h.media.emit(.failed)
        #expect(h.manager.phase == .ended(.failed))
        await h.drain()
        #expect(h.signaling.ends == ["\(id):failed"])
    }

    // MARK: - Interrupted audio calls (#224)

    /// Fire a specific pending delay even if a different call's recovery
    /// is still queued. Cancellation removes only the matching callback.
    @MainActor
    final class AudioTimers {
        private struct Timer {
            let id = UUID()
            let delay: Duration
            let fire: @MainActor () -> Void
        }
        private var timers: [Timer] = []

        func schedule(_ delay: Duration, _ fire: @escaping @MainActor () -> Void) -> () -> Void {
            let timer = Timer(delay: delay, fire: fire)
            timers.append(timer)
            return { [weak self, id = timer.id] in self?.timers.removeAll { $0.id == id } }
        }

        func pending(_ delay: Duration) -> Bool {
            timers.contains { $0.delay == delay }
        }

        func fire(_ delay: Duration) throws {
            let index = try #require(timers.firstIndex { $0.delay == delay })
            let timer = timers.remove(at: index)
            timer.fire()
        }
    }

    private func connectedCall(video: Bool = false, incoming: Bool = false, activate: Bool = true) async throws -> Harness {
        let h = Harness(bridge: true)
        h.manager.scheduleAudio = h.audioTimers.schedule
        if incoming {
            h.manager.handle(frame: offer(id: UUID().uuidString))
            h.manager.acceptIncoming()
        } else {
            h.manager.startCall(chatID: 42, peerUserID: 9, video: video)
            await h.drain()
            let id = try #require(h.manager.callID)
            h.manager.handle(frame: .callAnswer(callID: id, sdp: "v=0 answer"))
        }
        await h.drain()
        if activate { h.manager.systemDidActivateAudio() }
        h.media.emit(.connected)
        guard case .active = h.manager.phase else {
            Issue.record("Expected an established call")
            return h
        }
        // Keep the normal ended screen while the cue runs.
        h.manager.endedLinger = 2
        return h
    }

    #if os(iOS)
    @MainActor
    final class RecoverySession: CallAudioSession {
        var fails = false
        var isActive = false
        var isAudioEnabled = false
        var locked = false
        var attempts: [Bool] = []
        func lockForConfiguration() { locked = true }
        func unlockForConfiguration() { locked = false }
        func setActive(_ active: Bool) throws {
            #expect(locked)
            attempts.append(active)
            if fails { throw CocoaError(.userCancelled) }
            isActive = active
        }
    }

    @Test("Only successful manual recovery holds audio until the cue ends", arguments: [false, true])
    func recoveredAudioCue(fails: Bool) async throws {
        let h = try await connectedCall(incoming: true, activate: false)
        let session = RecoverySession()
        session.fails = fails
        h.media.recover = { WebRTCClient.recoverAudio(session) }
        // Even a stale positive session check cannot authorize a failed recovery.
        h.manager.interruptionCue.sessionActive = { fails || session.isActive }
        try h.audioTimers.fire(.seconds(1.5))
        #expect(session.attempts == [true])
        #expect(!session.locked)
        #expect(session.isAudioEnabled == !fails)
        h.media.emit(.failed)
        #expect(h.media.closed)
        #expect(session.isActive == !fails)
        if !fails {
            try h.audioTimers.fire(CallInterruptionTone.lead)
            #expect(session.isActive)
            #expect(h.cue.plays == 1)
            try h.audioTimers.fire(CallInterruptionTone.playback)
        }
        #expect(!h.audioTimers.pending(CallInterruptionTone.lead))
        #expect(h.bridge?.events.last == "ended:failed")
        #expect(h.cue.plays == (fails ? 0 : 1))
        #expect(!session.isActive)
        #expect(!session.isAudioEnabled)
        #expect(session.attempts == (fails ? [true] : [true, false]))
        #expect(!session.locked)
    }

    @Test("Deactivation after manual recovery cancels the cue and releases exactly once")
    func lostRecoveredAudio() async throws {
        let h = try await connectedCall(activate: false)
        let session = RecoverySession()
        h.media.recover = { WebRTCClient.recoverAudio(session) }
        try h.audioTimers.fire(.seconds(1.5))
        #expect(session.isActive)
        h.media.emit(.failed)
        h.manager.systemDidDeactivateAudio()
        #expect(!h.audioTimers.pending(CallInterruptionTone.lead))
        h.manager.startCall(chatID: 42, peerUserID: 9)
        #expect(session.attempts == [true, false])
        #expect(!session.isAudioEnabled)
        #expect(h.cue.plays == 0)
    }
    #endif

    @Test("Terminal media and explicit wire failure each play once, after closing media",
          .timeLimit(.minutes(1)), arguments: [false, true])
    func interruptionOnce(wire: Bool) async throws {
        let h = try await connectedCall(incoming: wire)
        let id = try #require(h.manager.callID)
        let (sent, signal) = AsyncStream<Void>.makeStream()
        h.signaling.onEndSent = { signal.yield(()) }
        let failed = ServerFrame.callEnd(callID: id, reason: "failed")
        if wire { h.manager.handle(frame: failed) }
        h.media.emit(.failed)
        h.manager.handle(frame: failed)
        h.media.emit(.failed)
        #expect(h.manager.phase == .ended(.failed))
        #expect(h.media.closed)
        #expect(h.endedCalls == 1)
        #expect(h.bridge?.events.last != "ended:failed")
        #expect(h.cue.plays == 0)
        try h.audioTimers.fire(CallInterruptionTone.lead)
        #expect(h.cue.plays == 1)
        #expect(h.bridge?.events.last != "ended:failed")
        try h.audioTimers.fire(CallInterruptionTone.playback)
        #expect(h.bridge?.events.filter { $0 == "ended:failed" }.count == 1)
        #expect(h.cue.plays == 1)
        #expect(h.cue.stops == 1)
        // The best-effort call_end send runs in its own task.
        if !wire {
            var iterator = sent.makeAsyncIterator()
            _ = await iterator.next()
        }
        #expect(h.signaling.ends == (wire ? [] : ["\(id):failed"]))
    }

    @Test("Recovered disconnect, lost signalling and ordinary End on either side are silent", arguments: [false, true])
    func recoveredThenEnded(remote: Bool) async throws {
        let h = try await connectedCall()
        let id = try #require(h.manager.callID)
        h.manager.signaling = nil
        h.media.emit(.disconnected)
        h.media.emit(.connected)
        #expect(!h.media.closed)
        #expect(h.cue.plays == 0)
        h.manager.signaling = h.signaling
        if remote {
            h.manager.handle(frame: .callEnd(callID: id, reason: "hangup"))
        } else {
            h.manager.hangUp()
        }
        h.media.emit(.failed)
        h.manager.handle(frame: .callEnd(callID: id, reason: "failed"))
        #expect(h.manager.phase == .ended(.hangup))
        #expect(h.cue.plays == 0)
    }

    @Test("No cue for a video call, a setup failure or an unknown wire reason")
    func silentFailures() async throws {
        let video = try await connectedCall(video: true)
        video.media.emit(.failed)
        let unknown = try await connectedCall()
        let id = try #require(unknown.manager.callID)
        unknown.manager.handle(frame: .callEnd(callID: id, reason: "unknown"))
        let setup = Harness(bridge: true)
        setup.manager.startCall(chatID: 42, peerUserID: 9)
        await setup.drain()
        setup.manager.systemDidActivateAudio()
        setup.media.emit(.failed)
        for h in [video, unknown, setup] {
            #expect(h.bridge?.events.last == "ended:failed")
            #expect(h.cue.plays == 0)
        }
    }

    @Test("An End already requested from CallKit wins even if failure arrives first")
    func endAwaitingCallKit() async throws {
        let h = try await connectedCall()
        h.bridge?.deferEnd = true
        h.manager.hangUp()
        h.media.emit(.failed)
        #expect(h.bridge?.events.last == "ended:failed")
        #expect(h.cue.plays == 0)
        h.manager.startCall(chatID: 42, peerUserID: 9)
        h.bridge?.refusePendingEnd?()
        #expect(h.manager.phase == .outgoing(ringing: false))
    }

    @Test("A matching remote or system End during the silent lead cancels playback", arguments: [false, true])
    func racingEnd(remote: Bool) async throws {
        let h = try await connectedCall()
        let id = try #require(h.manager.callID)
        let uuid = try #require(h.manager.callUUID)
        h.media.emit(.failed)
        #expect(h.audioTimers.pending(CallInterruptionTone.lead))
        if remote {
            h.manager.handle(frame: .callEnd(callID: id, reason: "hangup"))
        } else {
            h.manager.systemDidEnd(callID: uuid)
        }
        #expect(h.bridge?.events.last == "ended:failed")
        #expect(h.cue.plays == 0)
        #expect(!h.audioTimers.pending(CallInterruptionTone.lead))
    }

    @Test("Stale events cannot affect a replacement call or its cue")
    func staleFailureAndEnd() async throws {
        let h = try await connectedCall()
        let old = try #require(h.manager.callID)
        let uuid = try #require(h.manager.callUUID)
        h.media.emit(.failed)
        let next = FakeMedia()
        h.manager.makeMediaClient = { _, _ in next }
        h.manager.startCall(chatID: 42, peerUserID: 9)
        #expect(h.bridge?.events.suffix(2) == ["ended:failed", "outgoing:Anna"])
        #expect(!h.audioTimers.pending(CallInterruptionTone.lead))
        #expect(h.cue.plays == 0)
        await h.manager.pendingWork?.value
        let id = try #require(h.manager.callID)
        h.manager.handle(frame: .callAnswer(callID: id, sdp: "v=0 answer"))
        await h.manager.pendingWork?.value
        h.manager.systemDidActivateAudio()
        next.emit(.connected)
        h.media.emit(.failed)
        h.manager.handle(frame: .callEnd(callID: old, reason: "failed"))
        h.manager.systemDidEnd(callID: uuid)
        #expect(!next.closed)
        next.emit(.failed)
        h.manager.handle(frame: .callEnd(callID: old, reason: "hangup"))
        try h.audioTimers.fire(CallInterruptionTone.lead)
        #expect(h.audioTimers.pending(CallInterruptionTone.playback))
        #expect(h.cue.plays == 1)
        h.manager.handle(frame: offer(id: "replacement"))
        #expect(h.manager.phase == .incoming)
        #expect(h.cue.stops == 1)
        #expect(!h.audioTimers.pending(CallInterruptionTone.playback))
    }

    @Test("Inactive audio, deactivation, and provider reset cannot start or restart sound")
    func sessionLoss() async throws {
        let inactive = try await connectedCall()
        inactive.manager.interruptionCue.sessionActive = { false }
        inactive.media.emit(.failed)
        #expect(inactive.bridge?.events.last == "ended:failed")
        let lost = try await connectedCall()
        lost.media.emit(.failed)
        lost.manager.systemDidDeactivateAudio()
        lost.manager.systemDidActivateAudio()
        #expect(lost.bridge?.events.last == "ended:failed")
        let reset = try await connectedCall()
        reset.manager.systemDidReset()
        #expect(reset.media.closed)
        #expect(reset.manager.phase == .ended(.hangup))
        for h in [inactive, lost, reset] {
            #expect(h.cue.plays == 0)
        }
    }

    @Test("A refused player releases the system report without retry")
    func refusedCue() async throws {
        let h = try await connectedCall()
        h.cue.refuses = true
        h.media.emit(.failed)
        #expect(h.bridge?.events.last != "ended:failed")
        try h.audioTimers.fire(CallInterruptionTone.lead)
        #expect(!h.audioTimers.pending(CallInterruptionTone.playback))
        #expect(h.bridge?.events.last == "ended:failed")
        #expect(h.cue.plays == 0)
    }

    @Test("outgoing: a refused microphone places nothing")
    func microphoneDenied() async throws {
        let h = Harness(microphone: false)
        h.manager.startCall(chatID: 42, peerUserID: 9)
        await h.drain()
        #expect(h.phases.contains(.ended(.microphoneDenied)))
        #expect(h.signaling.sent.isEmpty)
    }

    // MARK: - Incoming

    @Test("incoming over the socket: offer, accept, answer, connected")
    func incomingHappyPath() async throws {
        let h = Harness()
        h.media.candidatesDuringLocalDescription = [candidateA]
        h.manager.handle(frame: offer(id: remoteID))
        #expect(h.manager.phase == .incoming)
        #expect(h.manager.direction == .incoming)
        #expect(h.manager.callID == remoteID)
        #expect(h.manager.callUUID == UUID(uuidString: remoteID))
        #expect(h.manager.peerUserID == 9)
        #expect(h.manager.peerName == "Anna")
        #expect(h.manager.chatID == 42)
        // Candidates that arrive while it rings wait for the description.
        h.manager.handle(frame: .callIce(callID: remoteID, candidate: candidateB))

        h.manager.acceptIncoming()
        #expect(h.manager.phase == .connecting)
        await h.drain()
        #expect(h.media.remote.count == 1)
        #expect(h.media.remote.first?.sdp == "v=0 remote offer")
        #expect(h.media.remote.first?.isOffer == true)
        #expect(h.media.remoteCandidates == [candidateB])
        #expect(h.signaling.sent.count == 2)
        #expect(h.signaling.sent[0] == .callAnswer(callID: remoteID, sdp: "v=0 answer"))
        #expect(h.signaling.sent[1] == .callIce(callID: remoteID, candidate: candidateA))

        h.media.emit(.connected)
        guard case .active = h.manager.phase else {
            Issue.record("expected active, got \(h.manager.phase)")
            return
        }
        h.manager.hangUp()
        #expect(h.manager.phase == .ended(.hangup))
        await h.drain()
        #expect(h.signaling.ends == ["\(remoteID):hangup"])
    }

    @Test("incoming via push: the offer arrives AFTER the accept and is answered then")
    func incomingViaPushAcceptedFirst() async throws {
        let h = Harness()
        let push = IncomingCallPush(callID: remoteID, chatID: 42, fromUserID: 9, callerName: "Anna")
        #expect(h.manager.handleIncomingPush(push))
        #expect(h.manager.phase == .incoming)
        #expect(h.manager.callID == remoteID)
        await h.drain()
        #expect(h.ensureConnectedCalls == 1, "the socket is brought up for the replay")

        h.manager.acceptIncoming()
        #expect(h.manager.phase == .connecting)
        await h.drain()
        #expect(h.signaling.sent.isEmpty, "nothing to answer yet")

        h.manager.handle(frame: offer(id: remoteID))
        await h.drain()
        #expect(h.media.remote.first?.sdp == "v=0 remote offer")
        #expect(h.signaling.sent == [.callAnswer(callID: remoteID, sdp: "v=0 answer")])

        // The same push again, or the same offer again, changes nothing.
        #expect(h.manager.handleIncomingPush(push))
        h.manager.handle(frame: offer(id: remoteID))
        await h.drain()
        #expect(h.media.remote.count == 1)
        #expect(h.signaling.sent.count == 1)
    }

    @Test("incoming via push: the offer arrives BEFORE the accept")
    func incomingViaPushOfferFirst() async throws {
        let h = Harness()
        let push = IncomingCallPush(callID: remoteID, chatID: 42, fromUserID: 9, callerName: "Anna")
        h.manager.handleIncomingPush(push)
        h.manager.handle(frame: offer(id: remoteID))
        #expect(h.manager.phase == .incoming)
        h.manager.acceptIncoming()
        await h.drain()
        #expect(h.signaling.sent == [.callAnswer(callID: remoteID, sdp: "v=0 answer")])
    }

    @Test("incoming via push while busy is refused, so the registrar can end what it reported")
    func incomingPushWhileBusy() async throws {
        let h = Harness()
        h.manager.startCall(chatID: 42, peerUserID: 9)
        let push = IncomingCallPush(callID: remoteID, chatID: 43, fromUserID: 10, callerName: "Bob")
        #expect(!h.manager.handleIncomingPush(push))
        #expect(h.manager.direction == .outgoing)
    }

    @Test("incoming: a duplicate offer is a no-op, and a foreign call's frames are ignored")
    func duplicateAndForeignFrames() async throws {
        let h = Harness()
        h.manager.handle(frame: offer(id: remoteID))
        h.manager.handle(frame: offer(id: remoteID))
        #expect(h.manager.phase == .incoming)
        #expect(h.phases.count == 1)

        let other = "6a1f0c3e-0000-4000-8000-00000000ffff"
        h.manager.handle(frame: .callAnswer(callID: other, sdp: "v=0"))
        h.manager.handle(frame: .callIce(callID: other, candidate: candidateA))
        h.manager.handle(frame: .callEnd(callID: other, reason: "hangup"))
        h.manager.handle(frame: .error(code: "peer_busy", message: "", clientMsgID: nil, callID: other))
        #expect(h.manager.phase == .incoming)
        #expect(h.manager.callID == remoteID)
        // Nor does a second, different offer replace the one ringing.
        h.manager.handle(frame: offer(id: other))
        #expect(h.manager.callID == remoteID)
    }

    @Test("incoming: decline sends decline; answered elsewhere just stops")
    func declineAndAnsweredElsewhere() async throws {
        let h = Harness()
        h.manager.handle(frame: offer(id: remoteID))
        h.manager.declineIncoming()
        #expect(h.manager.phase == .ended(.decline))
        await h.drain()
        #expect(h.signaling.ends == ["\(remoteID):decline"])
        #expect(h.manager.phase == .idle)

        let h2 = Harness()
        h2.manager.handle(frame: offer(id: remoteID))
        h2.manager.handle(frame: .callEnd(callID: remoteID, reason: "answered_elsewhere"))
        #expect(h2.manager.phase == .ended(.answeredElsewhere))
        await h2.drain()
        #expect(h2.signaling.sent.isEmpty)
        // A late frame for the call that just ended is not a new call.
        h2.manager.handle(frame: offer(id: remoteID))
        #expect(h2.manager.phase == .idle)
    }

    @Test("incoming: the ring guard gives up when the offer never comes",
          .timeLimit(.minutes(1)))
    func incomingGuard() async throws {
        let h = Harness()
        h.manager.ringTimeout = 0.05
        h.manager.handleIncomingPush(IncomingCallPush(callID: remoteID, chatID: 42, fromUserID: 9, callerName: "Anna"))
        await h.waitForEnd()
        #expect(h.manager.phase == .ended(.timeout) || h.manager.phase == .idle)
        #expect(h.endedCalls == 1)
        #expect(h.phases.contains(.ended(.timeout)))
    }

    @Test("incoming: the push's name is used only when the roster has no better one")
    func pushName() async throws {
        let h = Harness()
        h.manager.resolvePeer = { _ in (String(localized: "Someone"), 0) }
        h.manager.handleIncomingPush(IncomingCallPush(callID: remoteID, chatID: 42, fromUserID: 9, callerName: "Anna (push)"))
        #expect(h.manager.peerName == "Anna (push)")
    }

    // MARK: - The system bridge

    @Test("with a system bridge, answer and hang-up go through the system and come back")
    func bridgeRouting() async throws {
        let h = Harness(bridge: true)
        let bridge = try #require(h.bridge)
        h.manager.handle(frame: offer(id: remoteID))
        #expect(bridge.events == ["incoming:Anna"])

        h.manager.acceptIncoming()
        #expect(bridge.events.last == "requestAnswer")
        #expect(h.manager.phase == .connecting)
        await h.drain()
        h.media.emit(.connected)

        h.manager.hangUp()
        #expect(bridge.events.last == "requestEnd")
        #expect(h.manager.phase == .ended(.hangup))
        // The system asked for the end, so it is not told about it again.
        #expect(!bridge.events.contains("ended:hangup"))
        await h.drain()
        #expect(h.signaling.ends == ["\(remoteID):hangup"])
    }

    /// THE BUG. CallKit refuses a transaction — another app owns the system
    /// call, the provider was just reset, a carrier call is up — and the
    /// refusal used to be logged and dropped. With no system call UI to end
    /// from either, the in-app Hang Up did nothing and the call stayed up
    /// with the microphone live until the far side hung up or the app was
    /// force-quit. The guard timer is cancelled once media connects, so
    /// nothing else was coming to save it.
    @Test("a refused end still ends the call, so Hang Up is never inert")
    func refusedEndStillHangsUp() async throws {
        let h = Harness(bridge: true)
        let bridge = try #require(h.bridge)
        h.manager.handle(frame: offer(id: remoteID))
        h.manager.acceptIncoming()
        await h.drain()
        h.media.emit(.connected)
        // If this fails the call was already over and the rest of the test
        // would be measuring nothing.
        #expect(h.signaling.ends.isEmpty,
                "the call ended before the refusal could be tested; phase was \(String(describing: h.manager.phase))")

        bridge.refusesTransactions = true
        h.manager.hangUp()
        await h.drain()

        #expect(bridge.events.contains("refused"))
        // Asserted on the WIRE, not the phase: `.ended` is shown briefly and
        // then returns to `.idle`, so a phase check here passes or fails on
        // timing. Telling the far side is the durable consequence, and the
        // one that matters — without it they sit in a call alone while this
        // side holds a live microphone.
        #expect(h.signaling.ends == ["\(remoteID):hangup"],
                "the system refused and nothing ended the call")
    }

    /// The ringing side had a working exit already (`declineIncoming` does
    /// not go through the bridge), but ANSWERING did — so a refused answer
    /// left a call ringing that could not be picked up.
    @Test("a refused answer still answers the call")
    func refusedAnswerStillAnswers() async throws {
        let h = Harness(bridge: true)
        let bridge = try #require(h.bridge)
        h.manager.handle(frame: offer(id: remoteID))
        bridge.refusesTransactions = true

        h.manager.acceptIncoming()

        #expect(bridge.events.contains("refused"))
        #expect(h.manager.phase != .incoming,
                "the system refused and the call stayed ringing with no way in")
        await h.drain()
    }

    @Test("with a system bridge, an outgoing call is reported at each step and a remote end is reported back")
    func bridgeOutgoing() async throws {
        let h = Harness(bridge: true)
        let bridge = try #require(h.bridge)
        h.manager.startCall(chatID: 42, peerUserID: 9)
        let id = try #require(h.manager.callID)
        #expect(bridge.events == ["outgoing:Anna"])
        await h.drain()
        h.manager.handle(frame: .callAnswer(callID: id, sdp: "v=0 remote answer"))
        #expect(bridge.events.last == "connecting")
        await h.drain()
        h.media.emit(.connected)
        #expect(bridge.events.last == "connected")
        h.manager.handle(frame: .callEnd(callID: id, reason: "hangup"))
        #expect(bridge.events.last == "ended:hangup")
    }

    @Test("the system's own mute is mirrored")
    func systemMute() async throws {
        let h = Harness(bridge: true)
        h.manager.startCall(chatID: 42, peerUserID: 9)
        await h.drain()
        h.manager.systemDidSetMuted(true)
        #expect(h.manager.isMuted)
        #expect(h.media.muted == true)
    }

    // MARK: - Video calls (docs/protocol.md, "Video")

    private func videoOffer(id: String, from: Int64 = 9) -> ServerFrame {
        .callOffer(CallOfferPayload(callID: id, chatID: 42, fromUserID: from, sdp: "v=0 remote offer", video: true))
    }

    @Test("video outgoing: the flag threads to the bridge, the media client, the frame — and the camera starts on")
    func videoOutgoing() async throws {
        let h = Harness(bridge: true)
        #expect(h.manager.startCall(chatID: 42, peerUserID: 9, video: true))
        #expect(h.manager.isVideo)
        #expect(h.bridge?.events == ["outgoing:Anna:video"])
        let id = try #require(h.manager.callID)
        await h.drain()
        #expect(h.mediaVideo == [true])
        #expect(h.manager.isCameraOn)
        #expect(!h.manager.cameraDenied)
        // The camera state reaches media before the offer goes out.
        #expect(h.media.cameraEnabled == [true])
        #expect(h.signaling.sent.first == .callOffer(callID: id, chatID: 42, sdp: "v=0 offer", video: true))
    }

    // MARK: - Speaker route

    @Test("speaker: a choice made before the media client exists reaches it on creation, and is said again on audio activation")
    func speakerRouteIsReapplied() async throws {
        let h = Harness()
        #expect(h.manager.startCall(chatID: 42, peerUserID: 9))
        // Tapped while the call is still being placed: no media client yet.
        h.manager.toggleSpeaker()
        #expect(h.manager.isSpeaker)
        #expect(h.media.speaker.isEmpty)
        await h.drain()
        // Applied the moment the client existed, mute alongside it.
        #expect(h.media.speaker == [true])
        #expect(h.media.muted == false)
        // CallKit activates the session: the same route, said again.
        h.manager.systemDidActivateAudio()
        #expect(h.media.speaker == [true, true])
        h.manager.toggleSpeaker()
        #expect(h.media.speaker == [true, true, false])
        h.manager.systemDidActivateAudio()
        #expect(h.media.speaker == [true, true, false, false])
    }

    @Test("speaker: a video call is speaker-on from its first media client, and off stays off through activation")
    func videoSpeakerDefaultReachesMedia() async throws {
        let h = Harness()
        #expect(h.manager.startCall(chatID: 42, peerUserID: 9, video: true))
        #expect(h.manager.isSpeaker)
        await h.drain()
        #expect(h.media.speaker == [true])
        h.manager.toggleSpeaker()
        #expect(!h.manager.isSpeaker)
        h.manager.systemDidActivateAudio()
        #expect(h.media.speaker == [true, false, false])
    }

    @Test("video outgoing: a denied camera still places the call, camera off, with the status note")
    func videoCameraDenied() async throws {
        let h = Harness(camera: false)
        #expect(h.manager.startCall(chatID: 42, peerUserID: 9, video: true))
        let id = try #require(h.manager.callID)
        await h.drain()
        // NOT .microphoneDenied, not ended at all: the call went out.
        #expect(h.manager.phase == .outgoing(ringing: false))
        #expect(!h.manager.isCameraOn)
        #expect(h.manager.cameraDenied)
        #expect(h.media.cameraEnabled == [false])
        #expect(h.signaling.sent.first == .callOffer(callID: id, chatID: 42, sdp: "v=0 offer", video: true))
    }

    @Test("video: a refused microphone still ends the call, camera rules notwithstanding")
    func videoMicrophoneDenied() async throws {
        let h = Harness(microphone: false)
        h.manager.startCall(chatID: 42, peerUserID: 9, video: true)
        await h.drain()
        #expect(h.phases.contains(.ended(.microphoneDenied)))
        #expect(h.signaling.sent.isEmpty)
    }

    @Test("video: camera and flip toggles delegate to media, and are no-ops on a voice call")
    func videoToggles() async throws {
        let h = Harness()
        h.manager.startCall(chatID: 42, peerUserID: 9, video: true)
        await h.drain()
        #expect(h.media.cameraEnabled == [true])

        h.manager.toggleCamera()
        #expect(!h.manager.isCameraOn)
        #expect(h.media.cameraEnabled == [true, false])
        // Flip is gated on the camera being on.
        h.manager.flipCamera()
        #expect(h.media.flips == 0)
        h.manager.toggleCamera()
        #expect(h.manager.isCameraOn)
        h.manager.flipCamera()
        #expect(h.media.flips == 1)
        #expect(!h.manager.isFrontCamera)

        let voice = Harness()
        voice.manager.startCall(chatID: 42, peerUserID: 9)
        await voice.drain()
        voice.manager.toggleCamera()
        voice.manager.flipCamera()
        #expect(voice.media.cameraEnabled.isEmpty)
        #expect(voice.media.flips == 0)
        #expect(!voice.manager.isCameraOn)
    }

    @Test("video incoming over the socket: rings as video on the system UI, answers with video media")
    func videoIncomingOffer() async throws {
        let h = Harness(bridge: true)
        h.manager.handle(frame: videoOffer(id: remoteID))
        #expect(h.manager.isVideo)
        #expect(h.bridge?.events == ["incoming:Anna:video"])
        h.manager.acceptIncoming()
        await h.drain()
        #expect(h.mediaVideo == [true])
        #expect(h.manager.isCameraOn)
        #expect(h.signaling.sent.first == .callAnswer(callID: remoteID, sdp: "v=0 answer"))
    }

    @Test("video incoming via push: the push's flag rings video and survives to the answer")
    func videoIncomingPush() async throws {
        let h = Harness()
        let push = IncomingCallPush(callID: remoteID, chatID: 42, fromUserID: 9, callerName: "Anna", video: true)
        #expect(h.manager.handleIncomingPush(push))
        #expect(h.manager.isVideo)
        h.manager.acceptIncoming()
        h.manager.handle(frame: videoOffer(id: remoteID))
        await h.drain()
        #expect(h.mediaVideo == [true])
    }

    @Test("video: renderers set before media exists are attached once it does, and remote video tracks the delegate")
    func videoRenderers() async throws {
        let h = Harness()
        let local = FakeRenderer()
        let remote = FakeRenderer()
        h.manager.setLocalVideoRenderer(local)
        h.manager.setRemoteVideoRenderer(remote)
        h.manager.startCall(chatID: 42, peerUserID: 9, video: true)
        await h.drain()
        #expect(h.media.localRenderers == [true])
        #expect(h.media.remoteRenderers == [true])

        h.media.emitRemoteVideo(true)
        #expect(h.manager.isRemoteVideoActive)
        h.media.emitRemoteVideo(false)
        #expect(!h.manager.isRemoteVideoActive)
    }

    @Test("video: a surface dismantled after its replacement attached leaves the live one drawing")
    func staleVideoSurfaceDoesNotUnhookTheLiveOne() async throws {
        let h = Harness()
        h.manager.startCall(chatID: 42, peerUserID: 9, video: true)
        await h.drain()

        // Two view trees overlapping: the replacement is made before the
        // dying one is dismantled, so the dismantle lands last.
        let dying = FakeRenderer()
        let replacement = FakeRenderer()
        h.manager.setRemoteVideoRenderer(dying)
        h.manager.setRemoteVideoRenderer(replacement)

        h.manager.detachRemoteVideoRenderer(dying)

        // The live surface is untouched. Before the identity check this
        // cleared the renderer and the call was black for the rest of its
        // life, with nothing left to re-attach it (issue #38).
        #expect(h.media.attachedRemote === replacement)
        #expect(h.media.refusedDetaches == 0)

        // And the CURRENT surface still detaches when it is the one going.
        h.manager.detachRemoteVideoRenderer(replacement)
        #expect(h.media.attachedRemote == nil)

        // Same rule for the local preview, which leaves and re-enters the
        // tree on every camera toggle.
        let dyingLocal = FakeRenderer()
        let liveLocal = FakeRenderer()
        h.manager.setLocalVideoRenderer(dyingLocal)
        h.manager.setLocalVideoRenderer(liveLocal)
        h.manager.detachLocalVideoRenderer(dyingLocal)
        #expect(h.media.attachedLocal === liveLocal)
        h.manager.detachLocalVideoRenderer(liveLocal)
        #expect(h.media.attachedLocal == nil)
    }

    @Test("video: ending the call takes the remote picture down with the media, before the linger")
    func videoEndClearsRemotePicture() async throws {
        let h = Harness()
        // A linger long enough to observe the ended state in, not a reset.
        h.manager.endedLinger = 5
        h.manager.startCall(chatID: 42, peerUserID: 9, video: true)
        await h.drain()
        let id = try #require(h.manager.callID)
        // Answered and connected — the happy path's steps, since a hang
        // up from anywhere earlier is a cancel, not a hang-up.
        h.manager.handle(frame: .callAnswer(callID: id, sdp: "v=0 remote answer"))
        h.media.emit(.connected)
        guard case .active = h.manager.phase else {
            Issue.record("expected active, got \(h.manager.phase)")
            return
        }
        h.media.emitRemoteVideo(true)
        #expect(h.manager.isRemoteVideoActive)

        h.manager.hangUp()
        #expect(h.manager.phase == .ended(.hangup))
        #expect(h.media.closed)
        // The regression: this stayed true until resetToIdle, so the call
        // screen showed the frozen last frame for the whole ended linger.
        #expect(!h.manager.isRemoteVideoActive)
    }

    @Test("the first-frame relay forwards everything, and reports once per attachment")
    func firstFrameRelay() async throws {
        final class Recorder: NSObject, RTCVideoRenderer {
            var sizes: [CGSize] = []
            var frames = 0
            func setSize(_ size: CGSize) { sizes.append(size) }
            func renderFrame(_ frame: RTCVideoFrame?) { frames += 1 }
        }
        let recorder = Recorder()
        var fired = 0
        let relay = RemoteFirstFrameRelay(wrapping: recorder) { fired += 1 }

        var raw: CVPixelBuffer?
        CVPixelBufferCreate(nil, 2, 2, kCVPixelFormatType_32BGRA, nil, &raw)
        let frame = RTCVideoFrame(
            buffer: RTCCVPixelBuffer(pixelBuffer: try #require(raw)),
            rotation: ._0, timeStampNs: 0)

        relay.setSize(CGSize(width: 2, height: 2))
        relay.renderFrame(nil) // a renderer reset, not a picture
        relay.renderFrame(frame)
        relay.renderFrame(frame)
        for _ in 0..<4 { await Task.yield() }
        // Everything reached the wrapped renderer; the report came once,
        // on the first REAL frame.
        #expect(recorder.sizes == [CGSize(width: 2, height: 2)])
        #expect(recorder.frames == 3)
        #expect(fired == 1)

        // A fresh attachment (window reopened mid-call) reports again.
        let second = RemoteFirstFrameRelay(wrapping: recorder) { fired += 1 }
        second.renderFrame(frame)
        for _ in 0..<4 { await Task.yield() }
        #expect(fired == 2)
    }

    @Test("video incoming: the system answer never awaits the camera prompt — answers camera-off, camera on when granted later")
    func videoSystemAnswerDoesNotAwaitCamera() async throws {
        let h = Harness()
        let gate = CameraGate()
        h.manager.cameraGrantState = { nil }
        h.manager.requestCamera = { await gate.request() }
        h.manager.handle(frame: videoOffer(id: remoteID))
        // CallKit's CXAnswerCallAction path — no in-app pre-prompt.
        h.manager.systemDidAnswer()
        #expect(h.manager.phase == .connecting)
        await h.drain()
        // The answer went out while the (unshowable) prompt still hangs.
        #expect(h.signaling.sent.first == .callAnswer(callID: remoteID, sdp: "v=0 answer"))
        #expect(!h.manager.isCameraOn)
        #expect(!h.manager.cameraDenied, "undecided is not denied")
        #expect(h.media.cameraEnabled == [false])
        #expect(gate.asked)

        // The person grants it: the camera comes on like a manual toggle.
        gate.resolve(true)
        await h.waitUntil { h.manager.isCameraOn }
        #expect(h.manager.isCameraOn)
        #expect(!h.manager.cameraDenied)
        #expect(h.media.cameraEnabled == [false, true])
    }

    @Test("video incoming: a late camera refusal keeps the camera off, with the denied note")
    func videoSystemAnswerCameraDeniedLate() async throws {
        let h = Harness()
        let gate = CameraGate()
        h.manager.cameraGrantState = { nil }
        h.manager.requestCamera = { await gate.request() }
        h.manager.handle(frame: videoOffer(id: remoteID))
        h.manager.systemDidAnswer()
        await h.drain()
        #expect(h.signaling.sent.first == .callAnswer(callID: remoteID, sdp: "v=0 answer"))
        gate.resolve(false)
        await h.waitUntil { h.manager.cameraDenied }
        #expect(!h.manager.isCameraOn)
        #expect(h.manager.cameraDenied)
        #expect(h.media.cameraEnabled == [false])
    }

    @Test("video incoming: the in-app accept prompts FIRST, then answers with the decided camera")
    func videoInAppAcceptPromptsFirst() async throws {
        let h = Harness()
        let gate = CameraGate()
        var determined: Bool?
        h.manager.cameraGrantState = { determined }
        h.manager.requestCamera = {
            let granted = await gate.request()
            determined = granted
            return granted
        }
        h.manager.handle(frame: videoOffer(id: remoteID))
        h.manager.acceptIncoming()
        // Still ringing: nothing answered while the person reads the alert.
        #expect(h.manager.phase == .incoming)
        for _ in 0..<4 { await Task.yield() }
        #expect(h.signaling.sent.isEmpty)

        gate.resolve(true)
        await h.waitUntil { !h.signaling.sent.isEmpty }
        await h.drain()
        #expect(h.manager.phase == .connecting)
        #expect(h.manager.isCameraOn)
        #expect(h.media.cameraEnabled == [true])
        #expect(h.signaling.sent.first == .callAnswer(callID: remoteID, sdp: "v=0 answer"))
    }

    @Test("toggleCamera: turning on re-asks the grant — granted turns it on, refused keeps the note")
    func toggleCameraReasksTheGrant() async throws {
        // Denied at answer time, granted when the tap re-asks.
        let h = Harness(camera: false)
        h.manager.startCall(chatID: 42, peerUserID: 9, video: true)
        await h.drain()
        #expect(!h.manager.isCameraOn)
        #expect(h.manager.cameraDenied)
        h.manager.requestCamera = { true }
        h.manager.toggleCamera()
        await h.drain()
        #expect(h.manager.isCameraOn)
        #expect(!h.manager.cameraDenied)
        #expect(h.media.cameraEnabled == [false, true])

        // Still refused: the camera stays off and the note stays up —
        // no black self-tile under a "voice-only" footnote.
        let h2 = Harness(camera: false)
        h2.manager.startCall(chatID: 42, peerUserID: 9, video: true)
        await h2.drain()
        h2.manager.toggleCamera()
        await h2.drain()
        #expect(!h2.manager.isCameraOn)
        #expect(h2.manager.cameraDenied)
        #expect(h2.media.cameraEnabled == [false])

        // Granted meanwhile in Settings (the Mac's mid-call grant): the
        // tap turns the camera on synchronously and clears the stale note.
        let h3 = Harness(camera: false)
        h3.manager.startCall(chatID: 42, peerUserID: 9, video: true)
        await h3.drain()
        #expect(h3.manager.cameraDenied)
        h3.manager.cameraGrantState = { true }
        h3.manager.toggleCamera()
        #expect(h3.manager.isCameraOn)
        #expect(!h3.manager.cameraDenied)
    }

    @Test("speaker: starts ON for a video call, OFF for voice, and resets between calls")
    func speakerSeededByCallKind() async throws {
        let h = Harness()
        h.manager.startCall(chatID: 42, peerUserID: 9, video: true)
        #expect(h.manager.isSpeaker, "the .videoChat session routes to the speaker; the toggle must say so")
        h.manager.toggleSpeaker()
        #expect(!h.manager.isSpeaker)
        h.manager.hangUp()
        await h.drain()

        #expect(h.manager.startCall(chatID: 42, peerUserID: 9))
        #expect(!h.manager.isSpeaker, "a voice call starts at the receiver")
        h.manager.hangUp()
        await h.drain()

        let h2 = Harness()
        h2.manager.handle(frame: videoOffer(id: remoteID))
        #expect(h2.manager.isSpeaker, "an incoming video call rings speaker-first too")
    }

    @Test("voice: nothing changed — no video to media, no camera calls, the old byte-stable offer")
    func voiceUnchanged() async throws {
        let h = Harness(bridge: true)
        h.manager.startCall(chatID: 42, peerUserID: 9)
        let id = try #require(h.manager.callID)
        #expect(!h.manager.isVideo)
        #expect(h.bridge?.events == ["outgoing:Anna"])
        await h.drain()
        #expect(h.mediaVideo == [false])
        #expect(h.media.cameraEnabled.isEmpty)
        #expect(h.media.localRenderers.isEmpty)
        #expect(h.signaling.sent.first == .callOffer(callID: id, chatID: 42, sdp: "v=0 offer", video: false))
    }
}
