import SwiftUI
import CoreLocation

struct ContentView: View {
    @StateObject private var sensors = SensorFusionManager()
    @StateObject private var engine = ElevationLearningEngine()
    @Environment(\.scenePhase) private var scenePhase

    @State private var isFollowingUser: Bool = true
    @State private var recenterToken: Int = 0
    @State private var showSettings: Bool = false

    var body: some View {
        ZStack {
            // 1. Full-screen Offline-Caching OSM MapKit View
            OSMMapView(
                userLocation: sensors.currentLocation,
                userHeadingDeg: sensors.currentHeadingDeg,
                isFollowingUser: isFollowingUser,
                recenterToken: recenterToken,
                mapDataRevision: engine.mapDataRevision,
                engine: engine,
                onUserPan: {
                    if isFollowingUser { isFollowingUser = false }
                }
            )
            .ignoresSafeArea()

            // 2. HUD Overlay
            VStack(spacing: 10) {
                topPredictiveBanner
                    .padding(.horizontal, 12)
                    .padding(.top, 6)

                Spacer()

                bottomControlDock
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .onAppear {
            sensors.barometerLagSeconds = engine.settings.barometerLagSeconds
            sensors.isRecordingEnabled = engine.isRecording
            UIApplication.shared.isIdleTimerDisabled = engine.settings.keepScreenAwake

            sensors.onSegmentCompleted = { sample in
                engine.ingestSample(sample)
            }
            sensors.onLocationUpdated = { coord, speedMps, headingDeg, _ in
                engine.evaluateLookahead(at: coord, speedMps: speedMps, headingDeg: headingDeg)
            }
            sensors.start()
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .background || newPhase == .inactive {
                engine.flushToDiskNow()
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(engine: engine, sensors: sensors)
        }
    }

    // MARK: - Top Predictive I-See Banner

    private var topPredictiveBanner: some View {
        let lk = engine.lookahead
        let alert = lk.activeAlert
        let accent = alert.accentColor

        return VStack(spacing: 8) {
            // Alert header + Ahead Grade readout
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: alert.iconName)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(accent)
                    .frame(width: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(lk.hasCoverage ? alert.title : "MAPEANDO ROTA")
                            .font(.system(size: 14, weight: .heavy, design: .rounded))
                            .foregroundStyle(lk.hasCoverage ? accent : .white.opacity(0.85))
                        if lk.hasCoverage && lk.usedReverseFallback {
                            Text("INV")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.18))
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                    }
                    Text(lk.hasCoverage ? alert.actionHint : "Sem dados à frente — gravando em 1:1")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 1) {
                    if lk.hasCoverage {
                        Text(String(format: "%+.1f%%", lk.aheadGradePct))
                            .font(.system(size: 24, weight: .black, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(accent)
                        Text(String(format: "próx. %.0fm (%+.0fm)", lk.coveredDistanceM, lk.aheadDeltaHM))
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.75))
                    } else {
                        Text(String(format: "%+.1f%%", sensors.currentLiveGradePct))
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.8))
                        Text("atual (baro)")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
            }

            // Mini Elevation Profile Sparkline (next 300-600m)
            ElevationStripView(profile: lk.profile, accentColor: accent)
                .frame(height: 36)

            // Status pills: GPS Accuracy, Barometer, Database Samples
            HStack(spacing: 8) {
                gpsStatusBadge
                baroStatusBadge
                Spacer()
                Text("\(engine.segments.count) segs")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.92))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(alert == .none ? Color.white.opacity(0.15) : accent.opacity(0.85), lineWidth: alert == .none ? 1 : 2)
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }

    private var gpsStatusBadge: some View {
        let acc = sensors.horizontalAccuracyM
        let color: Color
        let label: String
        if acc < 0 {
            color = .red
            label = "GPS --"
        } else if acc <= 15 {
            color = .green
            label = String(format: "GPS ±%.0fm", acc)
        } else if acc <= 35 {
            color = .yellow
            label = String(format: "GPS ±%.0fm", acc)
        } else {
            color = .orange
            label = String(format: "GPS ±%.0fm (só mapa)", acc)
        }

        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.85))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.white.opacity(0.10))
        .clipShape(Capsule())
    }

    private var baroStatusBadge: some View {
        HStack(spacing: 4) {
            Circle().fill(sensors.isBarometerActive ? Color.cyan : Color.red).frame(width: 7, height: 7)
            Text(sensors.isBarometerActive ? "Baro 1:1 (-4,5s)" : "Sem Baro")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.white.opacity(0.10))
        .clipShape(Capsule())
    }

    // MARK: - Bottom Telemetry & Quick Controls

    private var bottomControlDock: some View {
        HStack(spacing: 10) {
            // Speedometer pod
            VStack(spacing: 0) {
                Text("\(Int(sensors.currentSpeedKmh.rounded()))")
                    .font(.system(size: 32, weight: .black, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                Text("km/h")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .frame(width: 74, height: 64)
            .background(Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.15), lineWidth: 1))

            Spacer()

            // Quick Action Pill: Record / Audio / Recenter / Settings
            HStack(spacing: 12) {
                // Record toggle
                Button {
                    engine.isRecording.toggle()
                    sensors.isRecordingEnabled = engine.isRecording
                    if !engine.isRecording {
                        engine.flushToDiskNow()
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: engine.isRecording ? "record.circle.fill" : "pause.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(engine.isRecording ? .red : .gray)
                        Text(engine.isRecording ? "Grav." : "Pausa")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .frame(width: 46, height: 48)
                }

                // Audio mode cycler
                Button {
                    var s = engine.settings
                    let all = AudioAlertMode.allCases
                    if let idx = all.firstIndex(of: s.audioMode) {
                        s.audioMode = all[(idx + 1) % all.count]
                    }
                    engine.updateSettings(s)
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: engine.settings.audioMode.iconName)
                            .font(.system(size: 20))
                            .foregroundStyle(engine.settings.audioMode == .muted ? .gray : .cyan)
                        Text(engine.settings.audioMode == .chimesAndVoice ? "Voz" : (engine.settings.audioMode == .chimesOnly ? "Bipe" : "Mudo"))
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .frame(width: 46, height: 48)
                }

                // 1-Tap Recenter button
                Button {
                    isFollowingUser = true
                    recenterToken += 1
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: isFollowingUser ? "location.fill" : "location")
                            .font(.system(size: 20))
                            .foregroundStyle(isFollowingUser ? .blue : .white)
                        Text("Centr.")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .frame(width: 46, height: 48)
                }

                // Settings & Export
                Button {
                    showSettings = true
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 20))
                            .foregroundStyle(.white)
                        Text("Config")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .frame(width: 46, height: 48)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.92))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.15), lineWidth: 1))
        }
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}
