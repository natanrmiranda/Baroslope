import SwiftUI

struct SettingsView: View {
    @ObservedObject var engine: ElevationLearningEngine
    @ObservedObject var sensors: SensorFusionManager
    @Environment(\.dismiss) private var dismiss

    @State private var csvShareURL: URL?
    @State private var showRestoreConfirm = false
    @State private var showClearConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Perfil do Veículo & Limiares I-See") {
                    Picker("Veículo", selection: Binding(
                        get: { engine.settings.preset },
                        set: { engine.applyPreset($0) }
                    )) {
                        ForEach(VehiclePreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Descida Roda-Livre (Neutro)")
                            Spacer()
                            Text(String(format: "-%.1f%%", engine.settings.glideDescentThresholdPct))
                                .monospacedDigit().bold().foregroundStyle(.cyan)
                        }
                        Slider(value: Binding(
                            get: { engine.settings.glideDescentThresholdPct },
                            set: { v in
                                var s = engine.settings
                                s.preset = .custom
                                s.glideDescentThresholdPct = (v * 10).rounded() / 10
                                if s.cutOffDescentThresholdPct < s.glideDescentThresholdPct + 0.4 {
                                    s.cutOffDescentThresholdPct = s.glideDescentThresholdPct + 0.5
                                }
                                engine.updateSettings(s)
                            }
                        ), in: 1.5...5.0, step: 0.1)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Descida 5ª Cut-Off (Engrenado)")
                            Spacer()
                            Text(String(format: "-%.1f%%", engine.settings.cutOffDescentThresholdPct))
                                .monospacedDigit().bold().foregroundStyle(.blue)
                        }
                        Slider(value: Binding(
                            get: { engine.settings.cutOffDescentThresholdPct },
                            set: { v in
                                var s = engine.settings
                                s.preset = .custom
                                s.cutOffDescentThresholdPct = (v * 10).rounded() / 10
                                engine.updateSettings(s)
                            }
                        ), in: 2.5...6.5, step: 0.1)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Alerta de Subida Forte")
                            Spacer()
                            Text(String(format: "+%.1f%%", engine.settings.climbAlertThresholdPct))
                                .monospacedDigit().bold().foregroundStyle(.orange)
                        }
                        Slider(value: Binding(
                            get: { engine.settings.climbAlertThresholdPct },
                            set: { v in
                                var s = engine.settings
                                s.preset = .custom
                                s.climbAlertThresholdPct = (v * 10).rounded() / 10
                                engine.updateSettings(s)
                            }
                        ), in: 2.0...6.0, step: 0.1)
                    }
                }

                Section("Alertas Sonoros & Antecedência") {
                    Picker("Modo de Áudio", selection: Binding(
                        get: { engine.settings.audioMode },
                        set: { mode in
                            var s = engine.settings
                            s.audioMode = mode
                            engine.updateSettings(s)
                        }
                    )) {
                        ForEach(AudioAlertMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Horizonte dinâmico")
                            Spacer()
                            Text("\(Int(engine.settings.dynamicLookaheadSeconds)) s (~\(Int(engine.settings.dynamicLookaheadSeconds * 25)) m a 90 km/h)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Slider(value: Binding(
                            get: { engine.settings.dynamicLookaheadSeconds },
                            set: { v in
                                var s = engine.settings
                                s.dynamicLookaheadSeconds = v.rounded()
                                engine.updateSettings(s)
                            }
                        ), in: 12...24, step: 1)
                    }

                    HStack {
                        Button("Testar Crista") {
                            AcousticAlertManager.shared.playTestAlert(kind: .crestISee, mode: engine.settings.audioMode)
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                        Button("Testar Cut-Off") {
                            AcousticAlertManager.shared.playTestAlert(kind: .descentCutOff, mode: engine.settings.audioMode)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Section("Calibração Barométrica (v1.1)") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Compensação de Lag do Barômetro")
                            Spacer()
                            Text(String(format: "%.1f s", engine.settings.barometerLagSeconds))
                                .monospacedDigit().bold()
                        }
                        Slider(value: Binding(
                            get: { engine.settings.barometerLagSeconds },
                            set: { v in
                                var s = engine.settings
                                s.barometerLagSeconds = (v * 2).rounded() / 2
                                engine.updateSettings(s)
                                sensors.barometerLagSeconds = s.barometerLagSeconds
                            }
                        ), in: 0.0...7.0, step: 0.5)
                        Text("Calibrado nos seus 713 km (r = 0,95 em 4,5 s). Escala 1:1 corrigida.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }

                    Toggle("Manter tela sempre acesa", isOn: Binding(
                        get: { engine.settings.keepScreenAwake },
                        set: { v in
                            var s = engine.settings
                            s.keepScreenAwake = v
                            engine.updateSettings(s)
                            UIApplication.shared.isIdleTimerDisabled = v
                        }
                    ))
                }

                Section("Base de Dados & Exportação") {
                    LabeledContent("Segmentos gravados", value: "\(engine.segments.count)")
                    LabeledContent("Amostra dupla (≥ 2 passadas)", value: "\(engine.segments.filter { $0.samples >= 2 }.count)")
                    LabeledContent("Sessão atual", value: String(format: "%.1f km (+%.0fm / -%.0fm)", sensors.sessionDistanceKm, sensors.sessionAscentM, sensors.sessionDescentM))

                    if let url = csvShareURL {
                        ShareLink(item: url) {
                            Label("Compartilhar BaroSlope_Rotas_v11.csv", systemImage: "square.and.arrow.up")
                                .font(.headline)
                        }
                    } else {
                        Button {
                            engine.flushToDiskNow()
                            csvShareURL = engine.exportCSVURL()
                        } label: {
                            Label("Preparar Exportação CSV", systemImage: "doc.text")
                        }
                    }

                    Button("Restaurar Rota Calibrada (Ipiaú ↔ Salvador)") {
                        showRestoreConfirm = true
                    }
                    .foregroundStyle(.blue)

                    Button("Limpar Toda a Base de Dados", role: .destructive) {
                        showClearConfirm = true
                    }
                }
            }
            .navigationTitle("BaroSlope v1.1")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fechar") { dismiss() }
                }
            }
            .confirmationDialog("Restaurar a rota calibrada de 357 km?", isPresented: $showRestoreConfirm) {
                Button("Restaurar 11.076 trechos calibrados") {
                    engine.restoreCalibratedSeed()
                    csvShareURL = nil
                }
                Button("Cancelar", role: .cancel) {}
            }
            .confirmationDialog("Apagar todos os segmentos gravados?", isPresented: $showClearConfirm) {
                Button("Apagar tudo", role: .destructive) {
                    engine.clearAllSegments()
                    csvShareURL = nil
                }
                Button("Cancelar", role: .cancel) {}
            }
        }
    }
}
