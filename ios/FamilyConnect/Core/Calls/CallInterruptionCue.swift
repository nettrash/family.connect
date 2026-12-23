//
//  CallInterruptionCue.swift
//  FamilyConnect
//

import AVFoundation
import os
import WebRTC

/// The three notes of sample 3 (#224). As with ringback, generate mono
/// PCM locally. The leading 80 ms of silence is spent waiting for a
/// racing End *before* starting the player. Keep the 150 ms tail.
nonisolated enum CallInterruptionTone {
    static let lead: Duration = .milliseconds(80)
    static let playback: Duration = .milliseconds(680)
    static let wav: Data = {
        let rate = 24_000
        var samples = [Double]()
        func note(_ hz: Double, ms: Int, level: Double, brightness: Double, attack: Double, release: Double) {
            let duration = Double(ms) / 1000
            var phase = 0.0
            for i in 0..<(ms * rate / 1000) {
                let t = Double(i) / Double(rate)
                phase += 2 * .pi * hz / Double(rate)
                let rise = sin(.pi / 2 * min(1, t / attack))
                let fall = sin(.pi / 2 * min(1, (duration - t) / release))
                let wave = sin(phase) + brightness * sin(2 * phase) + 0.055 * sin(3 * phase)
                let envelope = rise * rise * fall * fall * exp(-0.7 * t / duration)
                samples.append(level * wave * envelope)
            }
        }
        func silence(ms: Int) {
            samples.append(contentsOf: repeatElement(0, count: ms * rate / 1000))
        }

        note(783.99, ms: 123, level: 1, brightness: 0.24, attack: 0.018, release: 0.043)
        silence(ms: 22)
        note(659.25, ms: 138, level: 0.88, brightness: 0.22, attack: 0.018, release: 0.050)
        silence(ms: 22)
        note(493.88, ms: 225, level: 0.78, brightness: 0.18, attack: 0.022, release: 0.085)
        silence(ms: 150)

        let scale = 0.28 / (samples.map { abs($0) }.max() ?? 1)
        let pcm = samples.map { Int16(($0 * scale * Double(Int16.max)).rounded()) }
        return RingbackTone.wav(pcm: pcm, sampleRate: rate)
    }()
}

/// Schedule a single main-actor callback and return its cancellation action.
typealias CallAudioSchedule = @MainActor (Duration, @escaping @MainActor () -> Void) -> () -> Void

/// Owns only the local player and the outstanding CallKit end report.
/// Never arms for a future activation, retries, or changes the route.
@MainActor
final class CallInterruptionCue {
    var sessionLive = RingbackPlayer.sessionAlwaysLive
    var sessionActive: () -> Bool = {
        #if os(iOS)
        RTCAudioSession.sharedInstance().isActive
        #else
        true
        #endif
    }
    var makeSink: (Data) throws -> any RingbackSink = {
        try AVAudioPlayer(data: $0, fileTypeHint: AVFileType.wav.rawValue)
    }

    private var sink: (any RingbackSink)?
    private var cancelTimer: (() -> Void)?
    private var reportEnd: (() -> Void)?

    func play(schedule: @escaping CallAudioSchedule, reportEnd: @escaping () -> Void) {
        guard sessionLive, sessionActive() else {
            reportEnd()
            return
        }
        self.reportEnd = reportEnd
        cancelTimer = schedule(CallInterruptionTone.lead) { [weak self] in
            guard let self else { return }
            guard self.sessionLive, self.sessionActive(),
                  let player = try? self.makeSink(CallInterruptionTone.wav),
                  player.play() else {
                self.stop()
                return
            }
            self.sink = player
            AppLog.call.info("Call interruption cue started")
            // Keep the player and pending end report alive through playback.
            self.cancelTimer = schedule(CallInterruptionTone.playback) { self.stop() }
        }
    }

    func stop() {
        cancelTimer?()
        cancelTimer = nil
        sink?.stop()
        sink = nil
        let report = reportEnd
        reportEnd = nil
        report?()
    }
}
