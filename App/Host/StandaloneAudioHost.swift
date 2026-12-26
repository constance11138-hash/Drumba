import Foundation
import Combine
import AVFoundation

/// Standalone-only audio session & hardware lifecycle owner.
/// Excluded from future AUv3 targets where the DAW host exclusively manages AVAudioSession.
final class StandaloneAudioHost: ObservableObject {
    let audio: AudioEngine
    private var observers: [NSObjectProtocol] = []

    init(
        storage: KitStorage = KitStorage(),
        preferredSampleRate: Double = 44100.0,
        preferredIOBufferDuration: TimeInterval = 0.0058
    ) {
        let sessionError = Self.configureAudioSession(
            sampleRate: preferredSampleRate,
            ioBufferDuration: preferredIOBufferDuration
        )
        self.audio = AudioEngine(storage: storage)
        if let err = sessionError {
            self.audio.reportError(err)
        }
        registerSessionObservers()
    }

    deinit {
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private static func configureAudioSession(
        sampleRate: Double,
        ioBufferDuration: TimeInterval
    ) -> String? {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setPreferredSampleRate(sampleRate)
            try? session.setPreferredIOBufferDuration(ioBufferDuration)
            try session.setActive(true)
            return nil
        } catch {
            return "Audio session error: \(error.localizedDescription)"
        }
    }

    private func registerSessionObservers() {
        let nc = NotificationCenter.default

        let intObs = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            self?.handleInterruption(note)
        }

        let routeObs = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            self?.handleRouteChange()
        }

        observers = [intObs, routeObs]
    }

    private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }

        switch type {
        case .began:
            audio.suspendAudio()
        case .ended:
            try? AVAudioSession.sharedInstance().setActive(true)
            audio.resumeAudio()
        @unknown default:
            break
        }
    }

    private func handleRouteChange() {
        try? AVAudioSession.sharedInstance().setActive(true)
        audio.recoverAudioAfterRouteChange()
    }
}