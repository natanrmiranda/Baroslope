import Foundation

enum VehiclePreset: String, CaseIterable, Identifiable, Codable {
    case poloTSI = "polo_tsi"
    case cruzeTurbo = "cruze_turbo"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .poloTSI: return "VW Polo 1.0 TSI Manual"
        case .cruzeTurbo: return "Chevrolet Cruze 1.4T AT"
        case .custom: return "Personalizado"
        }
    }

    /// Declive mínimo para embalo / roda-livre a ~90 km/h (valor positivo, ex: 3.0 significa -3.0%)
    var defaultGlideThreshold: Double {
        switch self {
        case .poloTSI: return 3.0
        case .cruzeTurbo: return 2.7
        case .custom: return 3.0
        }
    }

    /// Declive mínimo para sustentar velocidade engrenado em última marcha (cut-off 0,0 L/100 km)
    var defaultCutOffThreshold: Double {
        switch self {
        case .poloTSI: return 4.0
        case .cruzeTurbo: return 3.6
        case .custom: return 4.0
        }
    }

    var defaultClimbThreshold: Double {
        switch self {
        case .poloTSI: return 3.5
        case .cruzeTurbo: return 3.5
        case .custom: return 3.5
        }
    }
}

enum AudioAlertMode: String, CaseIterable, Identifiable, Codable {
    case chimesAndVoice = "chimes_voice"
    case chimesOnly = "chimes_only"
    case muted = "muted"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chimesAndVoice: return "Bipes + Voz"
        case .chimesOnly: return "Só Bipes"
        case .muted: return "Silencioso"
        }
    }

    var iconName: String {
        switch self {
        case .chimesAndVoice: return "speaker.wave.3.fill"
        case .chimesOnly: return "bell.fill"
        case .muted: return "speaker.slash.fill"
        }
    }
}

struct BaroSlopeSettings: Codable, Equatable {
    var preset: VehiclePreset = .poloTSI
    var glideDescentThresholdPct: Double = 3.0     // -3.0% (roda-livre)
    var cutOffDescentThresholdPct: Double = 4.0    // -4.0% (5ª marcha cut-off)
    var climbAlertThresholdPct: Double = 3.5       // +3.5% (subida forte)
    var crestTransitionMinPct: Double = 2.0        // sobe >= +2% e desce <= -2%
    var audioMode: AudioAlertMode = .chimesAndVoice
    var dynamicLookaheadSeconds: Double = 18.0     // ~450m @ 90 km/h, ~500m @ 100 km/h
    var barometerLagSeconds: Double = 4.5          // compensação calibrada ida x volta
    var keepScreenAwake: Bool = true
    var autoRecordWhenDriving: Bool = true
}
