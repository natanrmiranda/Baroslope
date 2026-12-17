import SwiftUI
import CoreLocation

struct ContentView: View {
    @EnvironmentObject var engine: ElevationLearningEngine
    @State private var followUser: Bool = true
    @State private var showSettings: Bool = false

    var body: some View {
        ZStack(alignment: .top) {
            // Full-screen OpenStreetMap Navigation Canvas
            OSMMapView(
                userCoordinate: engine.currentDisplayCoordinate,
                userHeading: engine.currentDisplayHeading,
                segments: engine.learnedSegments,
                lookaheadIDs: engine.lookaheadSegmentIDs,
                thresholdPercent: engine.settings.gradeThresholdPercent,
                followUser: followUser,
                isSimulating: engine.isSimulating
            )
            .ignoresSafeArea()

            VStack(spacing: 12) {
                // Top Alert Banner (500m Lookahead)
                if let alert = engine.activeAlert {
                    SlopeAlertBanner(alert: alert)
                        .transition(.move(edge: .top).combined(with: .opacity))
                } else {
                    StatusTopPill(
                        baroActive: engine.sensorManager.barometerActive,
                        isSimulating: engine.isSimulating,
                        aheadCoverage: engine.aheadCoverageMeters,
                        lookaheadTarget: engine.settings.lookaheadMeters,
                        aheadGrade: engine.aheadMaxGradePercent
                    )
                }

                Spacer()

                // Right-side Floating Map Controls
                HStack {
                    Spacer()
                    VStack(spacing: 12) {
                        Button {
                            followUser.toggle()
                        } label: {
                            Image(systemName: followUser ? "location.fill" : "location")
                                .font(.title3)
                                .foregroundColor(followUser ? .black : .white)
                                .frame(width: 48, height: 48)
                                .background(followUser ? Color.orange : Color.black.opacity(0.75))
                                .clipShape(Circle())
                                .shadow(radius: 4)
                        }

                        Button {
                            engine.toggleSimulation()
                        } label: {
                            Image(systemName: engine.isSimulating ? "stop.fill" : "play.fill")
                                .font(.title3)
                                .foregroundColor(.white)
                                .frame(width: 48, height: 48)
                                .background(engine.isSimulating ? Color.red : Color.blue.opacity(0.85))
                                .clipShape(Circle())
                                .shadow(radius: 4)
                        }

                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape.fill")
                                .font(.title3)
                                .foregroundColor(.white)
                                .frame(width: 48, height: 48)
                                .background(Color.black.opacity(0.75))
                                .clipShape(Circle())
                                .shadow(radius: 4)
                        }
                    }
                    .padding(.trailing, 14)
                }

                // Bottom Automotive HUD Card
                TelemetryHUDCard(engine: engine)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            .padding(.top, 8)
            .animation(.spring(response: 0.35), value: engine.activeAlert != nil)
        }
        .onAppear {
            engine.startSensors()
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
    }
}

struct SlopeAlertBanner: View {
    let alert: SlopeAlert

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: alert.isUphill ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill")
                .font(.system(size: 40))
                .foregroundColor(.white)

            VStack(alignment: .leading, spacing: 2) {
                Text(alert.titleText)
                    .font(.caption.bold())
                    .foregroundColor(.white.opacity(0.9))

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(String(format: "%+.1f%%", alert.gradePercent))
                        .font(.system(size: 30, weight: .heavy, design: .rounded))
                        .foregroundColor(.white)

                    Text("em \(Int(alert.distanceAheadMeters))m")
                        .font(.headline)
                        .foregroundColor(.white.opacity(0.95))
                }

                Text(String(format: "Desnível Δh: %+.1f m • %dx aprendido", alert.totalDeltaHMeters, alert.sampleConfidence))
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.85))
            }

            Spacer()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(alert.isUphill ? Color.red.opacity(0.94) : Color.blue.opacity(0.94))
                .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
        )
        .padding(.horizontal, 12)
    }
}

struct StatusTopPill: View {
    let baroActive: Bool
    let isSimulating: Bool
    let aheadCoverage: Double
    let lookaheadTarget: Double
    let aheadGrade: Double

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(isSimulating ? Color.cyan : (baroActive ? Color.green : Color.yellow))
                .frame(width: 10, height: 10)

            if isSimulating {
                Text("MODO SIMULAÇÃO")
                    .font(.caption.bold())
                    .foregroundColor(.cyan)
            } else {
                Text(baroActive ? "BARÔMETRO ATIVO" : "GPS ALTITUDE")
                    .font(.caption.bold())
                    .foregroundColor(.white)
            }

            Divider()
                .frame(height: 14)
                .background(Color.white.opacity(0.3))

            if aheadCoverage >= 50 {
                Text(String(format: "À frente (%dm): %+.1f%%", Int(min(aheadCoverage, lookaheadTarget)), aheadGrade))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.white.opacity(0.9))
            } else {
                Text("Aprendendo trecho...")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .shadow(radius: 4)
    }
}

struct TelemetryHUDCard: View {
    @ObservedObject var engine: ElevationLearningEngine

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                MetricTile(
                    title: "VELOCIDADE",
                    value: String(format: "%.0f", engine.currentDisplaySpeedKmh),
                    unit: "km/h",
                    accent: .white
                )

                Divider().frame(height: 38).background(Color.white.opacity(0.2))

                MetricTile(
                    title: "INCLINAÇÃO ATUAL",
                    value: String(format: "%+.1f", engine.liveGradePercent),
                    unit: "%",
                    accent: gradeColor(engine.liveGradePercent)
                )

                Divider().frame(height: 38).background(Color.white.opacity(0.2))

                MetricTile(
                    title: "PRESSÃO",
                    value: String(format: "%.1f", engine.sensorManager.pressureHPa),
                    unit: "hPa",
                    accent: .cyan
                )
            }

            HStack {
                Label("\(engine.learnedSegments.count) trechos", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.75))

                Spacer()

                Text("Meta: ≥ \(String(format: "%.1f%%", engine.settings.gradeThresholdPercent)) a \(Int(engine.settings.lookaheadMeters))m")
                    .font(.caption2.bold())
                    .foregroundColor(.orange)

                Spacer()

                Button {
                    var updated = engine.settings
                    updated.voiceAlertsEnabled.toggle()
                    engine.updateSettings(updated)
                } label: {
                    Image(systemName: engine.settings.voiceAlertsEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.caption)
                        .foregroundColor(engine.settings.voiceAlertsEnabled ? .green : .gray)
                }
            }
            .padding(.horizontal, 8)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color(red: 0.08, green: 0.11, blue: 0.18).opacity(0.92))
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
    }

    private func gradeColor(_ grade: Double) -> Color {
        if abs(grade) >= engine.settings.gradeThresholdPercent {
            return grade >= 0 ? .red : .blue
        }
        return .green
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    let unit: String
    let accent: Color

    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.white.opacity(0.6))
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundColor(accent)
                    .monospacedDigit()
                Text(unit)
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.65))
            }
        }
        .frame(maxWidth: .infinity)
    }
}
