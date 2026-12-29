import Foundation
import SwiftUI

enum PredictiveAlertKind: String, Equatable {
    case none
    case crestISee          // Topo à frente: aliviar acelerador antes da crista
    case descentCutOff      // Descida forte <= -4.0%: manter engrenado em 5ª (cut-off 0.0)
    case descentGlide       // Descida moderada -3.0% a -3.9%: faixa de embalo / roda-livre
    case valleyMomentum     // Vale à frente: descendo agora + subida logo adiante
    case steepClimb         // Subida forte >= +3.5%: controlar consumo / preparar marcha

    var title: String {
        switch self {
        case .none: return "Trecho Estável"
        case .crestISee: return "CRISTA À FRENTE"
        case .descentCutOff: return "DESCIDA CUT-OFF (5ª)"
        case .descentGlide: return "DESCIDA RODA-LIVRE"
        case .valleyMomentum: return "VALE / EMBALO"
        case .steepClimb: return "SUBIDA FORTE"
        }
    }

    var actionHint: String {
        switch self {
        case .none: return "Mantenha cruzeiro suave"
        case .crestISee: return "Alivie o acelerador antes do topo"
        case .descentCutOff: return "Mantenha engrenado (0,0 L/100 km)"
        case .descentGlide: return "Faixa ideal de embalo / velejo"
        case .valleyMomentum: return "Aproveite o embalo p/ a subida"
        case .steepClimb: return "Controle o acelerador / prepare marcha"
        }
    }

    var iconName: String {
        switch self {
        case .none: return "road.lanes"
        case .crestISee: return "mountain.2.fill"
        case .descentCutOff: return "arrow.down.right.circle.fill"
        case .descentGlide: return "wind"
        case .valleyMomentum: return "arrow.down.right.and.arrow.up.right"
        case .steepClimb: return "arrow.up.right.circle.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .none: return Color(red: 0.22, green: 0.74, blue: 0.97)
        case .crestISee: return Color(red: 0.98, green: 0.80, blue: 0.08)
        case .descentCutOff: return Color(red: 0.15, green: 0.48, blue: 1.00)
        case .descentGlide: return Color(red: 0.13, green: 0.83, blue: 0.93)
        case .valleyMomentum: return Color(red: 0.29, green: 0.87, blue: 0.50)
        case .steepClimb: return Color(red: 0.97, green: 0.45, blue: 0.09)
        }
    }
}

struct ElevationProfilePoint: Identifiable, Equatable {
    let id: Int
    let distanceM: Double
    let relativeAltM: Double
    let gradePct: Double
}

struct LookaheadState: Equatable {
    var hasCoverage: Bool = false
    var usedReverseFallback: Bool = false
    var lookaheadWindowM: Double = 450.0
    var coveredDistanceM: Double = 0.0
    var aheadGradePct: Double = 0.0
    var aheadDeltaHM: Double = 0.0
    var behindGradePct: Double = 0.0
    var activeAlert: PredictiveAlertKind = .none
    var sampleConfidence: Int = 0
    var profile: [ElevationProfilePoint] = []
}
