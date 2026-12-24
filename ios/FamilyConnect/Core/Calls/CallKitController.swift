//
//  CallKitController.swift
//  FamilyConnect
//
//  The iPhone's half of a call's system UI: CallKit shows the incoming
//  call on the lock screen, puts an outgoing one in the status bar, lets
//  the person answer from their watch, and — the part that is not
//  cosmetic — owns the audio session's activation, which is what lets the
//  microphone run with the app in the background.
//
//  Two directions, exactly as CallSystemBridge says: CallManager reports
//  what happened and requests what the user asked for in the app's UI;
//  CallKit calls back into `perform` with an action, and THAT is what
//  moves the state machine — so the system's call and the app's are one.
//

#if os(iOS)

import AVFAudio
import CallKit
import Foundation
import os

@MainActor
final class CallKitController: NSObject, CallSystemBridge {

    weak var manager: CallManager?

    private let provider: CXProvider
    private let callController = CXCallController()

    override init() {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = true
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        // A call with a member linked to a device contact carries that
        // contact's number or e-mail, in both directions (`handle`), so
        // Recents files it under the contact; anybody else's carries a
        // `.generic` name. The two contact types are also what makes the
        // Phone app offer Family on a contact's phone numbers and e-mails —
        // in Favorites and on the contact card — and hand the app that
        // contact to resolve (CallIntents, ContactLinks); nothing here
        // dials a number.
        configuration.supportedHandleTypes = [.generic, .phoneNumber, .emailAddress]
        // A Family call is a call: it belongs in Recents like any other,
        // named after the person (localizedCallerName), and tapping it
        // there calls them again (CallIntents).
        configuration.includesCallsInRecents = true
        provider = CXProvider(configuration: configuration)
        super.init()
        // nil queue = the main queue, which is where the manager lives.
        provider.setDelegate(self, queue: nil)
    }

    // MARK: - CallSystemBridge

    func reportOutgoing(callID: UUID, peerUserID: Int64, peerName: String, isVideo: Bool) {
        let link = ContactLinks.shared.link(for: peerUserID)
        let action = CXStartCallAction(call: callID, handle: Self.handle(peerName: peerName, link: link))
        action.isVideo = isVideo
        request(action) {
            // A refused START is the case that produced this whole bug: no
            // system call exists, so there is no system UI to end the call
            // from, and the later `requestEnd` will be refused too. That
            // second refusal is now handled — the manager ends the call
            // in-app — so the call remains usable through the app's own UI
            // rather than becoming untouchable. Logged loudly because it
            // also means no Recents entry and no lock-screen controls.
            AppLog.push.error("CallKit refused to start the call; it runs in-app only")
        }
        CallDonation.donate(peerUserID: peerUserID, peerName: peerName, video: isVideo, contactIdentifier: link?.contactIdentifier)
    }

    /// The system's handle for a call with this member, OUTGOING OR
    /// INCOMING. The Recents row shows a handle's raw value unless the
    /// system can map it to a contact, and it maps phone numbers and
    /// e-mails — so a member linked to a device contact (ContactLinks) is
    /// reported by that contact's number (or e-mail), and the row carries
    /// the contact's name and photo like any call. iOS 26's Phone app files
    /// every call it cannot map under Unknown Callers, which is where every
    /// incoming Family call went while incoming calls kept the name
    /// (issue #92). An unlinked member is reported by their display name — a
    /// deliberate choice over the id (CallHandle): names are write-once
    /// in this protocol, the row stays readable, and tapping it comes
    /// back through CallIntents, where CallRequestRouter turns the number
    /// or the name back into the member (two members with one name are
    /// asked about; linking a contact ends that).
    static func handle(peerName: String, link: ContactLink?) -> CXHandle {
        if let number = link?.phoneNumbers.first, !number.isEmpty {
            return CXHandle(type: .phoneNumber, value: number)
        }
        if let email = link?.emailAddresses.first, !email.isEmpty {
            return CXHandle(type: .emailAddress, value: email)
        }
        return CXHandle(type: .generic, value: peerName)
    }

    func reportOutgoingConnecting(callID: UUID) {
        provider.reportOutgoingCall(with: callID, startedConnectingAt: nil)
    }

    func reportOutgoingConnected(callID: UUID) {
        provider.reportOutgoingCall(with: callID, connectedAt: nil)
    }

    func reportIncoming(callID: UUID, peerUserID: Int64?, peerName: String, hasVideo: Bool) {
        reportIncoming(callID: callID, peerUserID: peerUserID, peerName: peerName, hasVideo: hasVideo) { _ in }
    }

    /// The push path's version, whose completion the PushKit delegate
    /// waits on. Never skipped on an error: iOS terminates an app that
    /// receives a VoIP push and reports no call.
    func reportIncoming(callID: UUID, peerUserID: Int64?, peerName: String, hasVideo: Bool, completion: @escaping @Sendable (Error?) -> Void) {
        let link = peerUserID.flatMap { ContactLinks.shared.link(for: $0) }
        let update = Self.incomingUpdate(peerName: peerName, hasVideo: hasVideo, link: link)
        provider.reportNewIncomingCall(with: callID, update: update) { error in
            if let error {
                AppLog.push.error("CallKit refused the incoming call: \(String(describing: error))")
            }
            completion(error)
        }
    }

    /// What an INCOMING call is reported as: the same handle an outgoing
    /// call to this member gets (`handle`), and the name.
    ///
    /// It used to keep the `.generic` name even for a linked member, so that
    /// linking could not make a call less likely to ring: a phone-number
    /// handle goes through the block list and Focus before it may ring. But
    /// that is the point of linking — the person said this member IS that
    /// contact, so a Family call from them now rings, or stays quiet, exactly
    /// as that contact's phone call would; and a name the system cannot map
    /// is an unknown caller, which iOS 26 files under Unknown Callers and
    /// "Silence Unknown Callers" may silence (issue #92).
    static func incomingUpdate(peerName: String, hasVideo: Bool, link: ContactLink?) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = handle(peerName: peerName, link: link)
        update.localizedCallerName = peerName
        update.hasVideo = hasVideo
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsHolding = false
        update.supportsDTMF = false
        return update
    }

    func reportEnded(callID: UUID, reason: CallEndReason) {
        let mapped: CXCallEndedReason
        switch reason {
        case .hangup, .cancel, .decline:
            mapped = .remoteEnded
        case .timeout:
            mapped = .unanswered
        case .answeredElsewhere:
            mapped = .answeredElsewhere
        case .failed, .busy, .unreachable, .unavailable, .videoUnavailable, .microphoneDenied:
            mapped = .failed
        }
        provider.reportCall(with: callID, endedAt: nil, reason: mapped)
    }

    func requestAnswer(callID: UUID, onRefused: @escaping () -> Void) {
        request(CXAnswerCallAction(call: callID), onRefused: onRefused)
    }

    func requestEnd(callID: UUID, onRefused: @escaping () -> Void) {
        request(CXEndCallAction(call: callID), onRefused: onRefused)
    }

    /// Perform a system action, and TELL THE CALLER IF IT WAS REFUSED.
    ///
    /// This used to log the error and drop it. That is what made the in-app
    /// Hang Up inert whenever CallKit declined the transaction — which it
    /// does when another app owns the system call, when the provider has
    /// just been reset, or when a carrier call is up. With no system call UI
    /// to end it from either, the call stayed up with a live microphone.
    private func request(_ action: CXAction, onRefused: @escaping () -> Void) {
        callController.request(CXTransaction(action: action)) { error in
            guard let error else { return }
            AppLog.push.error("CallKit transaction failed: \(String(describing: error))")
            // Back to the main actor: the manager's state machine lives
            // there, and this completion arrives on an arbitrary queue.
            Task { @MainActor in onRefused() }
        }
    }
}

// MARK: - CXProviderDelegate (main queue → main actor)

extension CallKitController: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        // The delegate queue is main. Do not let queued playback get
        // ahead of a reset, End or loss of audio already delivered here.
        MainActor.assumeIsolated {
            self.manager?.systemDidReset()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        Task { @MainActor in
            // The manager knows the call's kind; a video call's session is
            // mode .videoChat (speaker by default).
            WebRTCClient.configureAudioSessionForCall(video: self.manager?.isVideo ?? false)
            action.fulfill()
            // The person's NAME for the system UI, said once the call is
            // the provider's (after the fulfil — an update before it may
            // be dropped). Incoming calls carry it on the CXCallUpdate
            // that reports them; an outgoing one has to be told.
            if let name = self.manager?.peerName, !name.isEmpty {
                let update = CXCallUpdate()
                update.remoteHandle = action.handle
                update.localizedCallerName = name
                update.hasVideo = action.isVideo
                update.supportsGrouping = false
                update.supportsUngrouping = false
                update.supportsHolding = false
                update.supportsDTMF = false
                provider.reportCall(with: action.callUUID, updated: update)
            }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        Task { @MainActor in
            WebRTCClient.configureAudioSessionForCall(video: self.manager?.isVideo ?? false)
            self.manager?.systemDidAnswer()
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated {
            self.manager?.systemDidEnd(callID: action.callUUID)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        let muted = action.isMuted
        Task { @MainActor in
            self.manager?.systemDidSetMuted(muted)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated {
            WebRTCClient.audioSessionDidActivate(audioSession)
            // The route, now that there is a live session to route.
            self.manager?.systemDidActivateAudio()
        }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated {
            WebRTCClient.audioSessionDidDeactivate(audioSession)
            self.manager?.systemDidDeactivateAudio()
        }
    }
}

#endif
