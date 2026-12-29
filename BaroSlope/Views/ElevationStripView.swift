import SwiftUI

/// Compact live sparkline showing the next 300–600 m elevation profile ahead of the vehicle.
struct ElevationStripView: View {
    let profile: [ElevationProfilePoint]
    let accentColor: Color

    var body: some View {
        GeometryReader { geo in
            if profile.count >= 2 {
                let maxDist = max(1.0, profile.last?.distanceM ?? 500.0)
                let alts = profile.map(\.relativeAltM)
                let minAlt = min(-4.0, alts.min() ?? -4.0)
                let maxAlt = max(4.0, alts.max() ?? 4.0)
                let spanAlt = max(8.0, maxAlt - minAlt)

                ZStack {
                    // Baseline zero-elevation reference
                    let zeroY = geo.size.height * (1.0 - (0.0 - minAlt) / spanAlt)
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: zeroY))
                        p.addLine(to: CGPoint(x: geo.size.width, y: zeroY))
                    }
                    .stroke(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                    // Filled terrain silhouette
                    Path { p in
                        for (idx, pt) in profile.enumerated() {
                            let x = (pt.distanceM / maxDist) * geo.size.width
                            let y = geo.size.height * (1.0 - (pt.relativeAltM - minAlt) / spanAlt)
                            if idx == 0 {
                                p.move(to: CGPoint(x: x, y: geo.size.height))
                                p.addLine(to: CGPoint(x: x, y: y))
                            } else {
                                p.addLine(to: CGPoint(x: x, y: y))
                            }
                        }
                        p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [accentColor.opacity(0.45), accentColor.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    // Crisp top elevation curve
                    Path { p in
                        for (idx, pt) in profile.enumerated() {
                            let x = (pt.distanceM / maxDist) * geo.size.width
                            let y = geo.size.height * (1.0 - (pt.relativeAltM - minAlt) / spanAlt)
                            if idx == 0 {
                                p.move(to: CGPoint(x: x, y: y))
                            } else {
                                p.addLine(to: CGPoint(x: x, y: y))
                            }
                        }
                    }
                    .stroke(accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
            } else {
                HStack {
                    Spacer()
                    Text("Aguardando trecho mapeado à frente...")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.6))
                    Spacer()
                }
                .frame(maxHeight: .infinity)
            }
        }
    }
}
