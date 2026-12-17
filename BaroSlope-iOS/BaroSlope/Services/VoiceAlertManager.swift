import Foundation
import AVFoundation
import CoreLocation

final class VoiceAlertManager {
    static let shared = VoiceAlertManager()

    private let synthesizer = AVSpeechSynthesizer()
    private var lastAlertTime: Date = .distantPast
    private var lastAlertLocation: CLLocationCoordinate2D?
    private var lastAlertWasUphill: Bool?

    private init() {
        configureAudioSession()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .voicePrompt,
                options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers]
            )
            try session.setActive(true)
        } catch {
            // Audio session configuration best effort
        }
    }

    func resetCooldown() {
        lastAlertTime = .distantPast
        lastAlertLocation = nil
        lastAlertWasUphill = nil
    }

    func speakIfAppropriate(alert: SlopeAlert, currentLocation: CLLocationCoordinate2D) {
        let now = Date()
        let timeElapsed = now.timeIntervalSince(lastAlertTime)

        if let prevLoc = lastAlertLocation,
           let prevUphill = lastAlertWasUphill,
           prevUphill == alert.isUphill {
            let distMoved = GeoMath.distance(from: prevLoc, to: currentLocation)
            // Cooldown: do not repeat same type of alert within 35s and <350m traveled
            if timeElapsed < 35.0 && distMoved < 350.0 {
                return
            }
        } else if timeElapsed < 12.0 {
            return
        }

        lastAlertTime = now
        lastAlertLocation = currentLocation
        lastAlertWasUphill = alert.isUphill

        let roundedDist = Int((alert.distanceAheadMeters / 50.0).rounded() * 50.0)
        let displayDist = max(50, roundedDist)
        let formattedGrade = String(format: "%.1f", alert.absGrade).replacingOccurrences(of: ".", with: " vírgula ")
        let slopeType = alert.isUphill ? "aclive" : "declive"
        let message = "Atenção: \(slopeType) de \(formattedGrade) por cento em \(displayDist) metros."

        speak(text: message)
    }

    func speak(text: String) {
        configureAudioSession()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "pt-BR")
        utterance.rate = 0.52
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        synthesizer.speak(utterance)
    }
}
