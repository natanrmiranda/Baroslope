import Foundation
import AVFoundation

final class AcousticAlertManager: NSObject {
    static let shared = AcousticAlertManager()

    private let synthesizer = AVSpeechSynthesizer()
    private var activePlayer: AVAudioPlayer?
    private var lastAlertTime: [PredictiveAlertKind: Date] = [:]
    private var lastAnyAlertTime: Date = .distantPast

    private override init() {
        super.init()
        configureAudioSession()
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playback,
                mode: .voicePrompt,
                options: [.duckOthers, .mixWithOthers]
            )
            try session.setActive(true, options: [])
        } catch {
            // Audio session may fail on simulator; ignore gracefully
        }
    }

    func triggerAlert(
        kind: PredictiveAlertKind,
        aheadGradePct: Double,
        lookaheadM: Double,
        mode: AudioAlertMode
    ) {
        guard kind != .none, mode != .muted else { return }

        let now = Date()
        // Global anti-spam guard: at least 7 seconds between any two alerts
        guard now.timeIntervalSince(lastAnyAlertTime) >= 7.0 else { return }
        // Per-kind cooldown: at least 22 seconds before repeating same alert type
        if let prev = lastAlertTime[kind], now.timeIntervalSince(prev) < 22.0 {
            return
        }

        lastAlertTime[kind] = now
        lastAnyAlertTime = now

        configureAudioSession()

        // 1. Play crisp synthesized chime immediately (2-stage acoustic signature)
        let tones = chimePattern(for: kind)
        playChime(tones: tones)

        // 2. Optionally speak concise PT-BR guidance right after the chime
        if mode == .chimesAndVoice {
            let phrase = spokenPhrase(for: kind, gradePct: aheadGradePct)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.speak(phrase)
            }
        }
    }

    func playTestAlert(kind: PredictiveAlertKind, mode: AudioAlertMode) {
        guard mode != .muted else { return }
        configureAudioSession()
        playChime(tones: chimePattern(for: kind))
        if mode == .chimesAndVoice {
            let sampleGrade: Double
            switch kind {
            case .descentCutOff: sampleGrade = -4.5
            case .descentGlide: sampleGrade = -3.3
            case .steepClimb: sampleGrade = 4.2
            default: sampleGrade = -3.5
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.speak(self?.spokenPhrase(for: kind, gradePct: sampleGrade) ?? "")
            }
        }
    }

    private func spokenPhrase(for kind: PredictiveAlertKind, gradePct: Double) -> String {
        let absG = abs(gradePct)
        let gradeText = String(format: "%.1f", absG).replacingOccurrences(of: ".", with: " vírgula ")
        switch kind {
        case .none:
            return ""
        case .crestISee:
            return "Topo à frente, alivie o acelerador"
        case .descentCutOff:
            return "Descida forte, \(gradeText) por cento, mantenha engrenado"
        case .descentGlide:
            return "Descida suave, \(gradeText) por cento"
        case .valleyMomentum:
            return "Subida após a descida, aproveite o embalo"
        case .steepClimb:
            return "Subida forte à frente, \(gradeText) por cento"
        }
    }

    private func speak(_ text: String) {
        guard !text.isEmpty else { return }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "pt-BR")
        utterance.rate = 0.53
        utterance.volume = 1.0
        synthesizer.speak(utterance)
    }

    // MARK: - In-Memory PCM WAV Tone Synthesizer (Zero external assets)

    private struct ToneSpec {
        let freqHz: Double
        let durationSec: Double
        let gapAfterSec: Double
    }

    private func chimePattern(for kind: PredictiveAlertKind) -> [ToneSpec] {
        switch kind {
        case .none:
            return []
        case .crestISee:
            // Up-then-down crest chime (A5 -> E5)
            return [
                ToneSpec(freqHz: 880, durationSec: 0.11, gapAfterSec: 0.04),
                ToneSpec(freqHz: 659, durationSec: 0.16, gapAfterSec: 0.0)
            ]
        case .descentCutOff:
            // Crisp double descending alert (G5 -> C5)
            return [
                ToneSpec(freqHz: 784, durationSec: 0.10, gapAfterSec: 0.05),
                ToneSpec(freqHz: 523, durationSec: 0.18, gapAfterSec: 0.0)
            ]
        case .descentGlide:
            // Gentle single soft ping (E5)
            return [
                ToneSpec(freqHz: 659, durationSec: 0.16, gapAfterSec: 0.0)
            ]
        case .valleyMomentum:
            // Rising momentum double chime (D5 -> A5)
            return [
                ToneSpec(freqHz: 587, durationSec: 0.10, gapAfterSec: 0.04),
                ToneSpec(freqHz: 880, durationSec: 0.15, gapAfterSec: 0.0)
            ]
        case .steepClimb:
            // Low steady attention tone (C5)
            return [
                ToneSpec(freqHz: 440, durationSec: 0.18, gapAfterSec: 0.0)
            ]
        }
    }

    private func playChime(tones: [ToneSpec]) {
        guard !tones.isEmpty, let wavData = synthesizeWAV(tones: tones) else { return }
        do {
            let player = try AVAudioPlayer(data: wavData)
            player.volume = 0.9
            player.prepareToPlay()
            player.play()
            self.activePlayer = player
        } catch {
            // Ignore audio playback errors gracefully
        }
    }

    private func synthesizeWAV(tones: [ToneSpec], sampleRate: Int = 22050) -> Data? {
        var pcmSamples = [Int16]()
        for tone in tones {
            let nTone = Int(tone.durationSec * Double(sampleRate))
            let fadeSamples = max(1, Int(0.015 * Double(sampleRate)))
            for i in 0..<nTone {
                let t = Double(i) / Double(sampleRate)
                var env = 1.0
                if i < fadeSamples {
                    env = Double(i) / Double(fadeSamples)
                } else if i > nTone - fadeSamples {
                    env = Double(nTone - i) / Double(fadeSamples)
                }
                // Warm fundamental + gentle 2nd harmonic
                let wave = 0.80 * sin(2.0 * .pi * tone.freqHz * t) + 0.20 * sin(4.0 * .pi * tone.freqHz * t)
                let sample = Int16(max(-32767.0, min(32767.0, wave * env * 22000.0)))
                pcmSamples.append(sample)
            }
            let nGap = Int(tone.gapAfterSec * Double(sampleRate))
            if nGap > 0 {
                pcmSamples.append(contentsOf: repeatElement(Int16(0), count: nGap))
            }
        }

        let dataByteCount = pcmSamples.count * 2
        let fileSize = 36 + dataByteCount
        var data = Data(capacity: 44 + dataByteCount)

        func appendASCII(_ str: String) { data.append(contentsOf: str.utf8) }
        func appendUInt32(_ val: UInt32) {
            var le = val.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }
        func appendUInt16(_ val: UInt16) {
            var le = val.littleEndian
            data.append(Data(bytes: &le, count: 2))
        }

        appendASCII("RIFF")
        appendUInt32(UInt32(fileSize))
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendUInt32(16)
        appendUInt16(1) // PCM
        appendUInt16(1) // Mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2))
        appendUInt16(2)
        appendUInt16(16)
        appendASCII("data")
        appendUInt32(UInt32(dataByteCount))

        pcmSamples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                data.append(UnsafeBufferPointer(start: UnsafeRawPointer(base).assumingMemoryBound(to: UInt8.self), count: dataByteCount))
            }
        }
        return data
    }
}
