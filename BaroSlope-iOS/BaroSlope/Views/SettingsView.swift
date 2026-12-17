import SwiftUI

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct SettingsView: View {
    @EnvironmentObject var engine: ElevationLearningEngine
    @Environment(\.dismiss) private var dismiss

    @State private var draft: AppSettings = AppSettings()
    @State private var showClearConfirm = false
    @State private var exportURL: URL?
    @State private var showShareSheet = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Critério de Alerta") {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Distância de aviso (Lookahead)")
                            Spacer()
                            Text("\(Int(draft.lookaheadMeters)) m")
                                .bold()
                                .foregroundColor(.orange)
                        }
                        Slider(value: $draft.lookaheadMeters, in: 200...1000, step: 50)
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("Desnível mínimo")
                            Spacer()
                            Text(String(format: "%.1f%%", draft.gradeThresholdPercent))
                                .bold()
                                .foregroundColor(.orange)
                        }
                        Slider(value: $draft.gradeThresholdPercent, in: 1.5...10.0, step: 0.5)
                    }

                    Picker("Alertar para", selection: $draft.alertMode) {
                        ForEach(AlertDirectionMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    Toggle("Alertas de voz (PT-BR)", isOn: $draft.voiceAlertsEnabled)
                }

                Section("Aprendizado Barométrico") {
                    Toggle("Aprender rotas automaticamente", isOn: $draft.learningEnabled)
                    Toggle("Manter tela acesa ao dirigir", isOn: $draft.keepScreenAwake)

                    HStack {
                        Text("Segmentos aprendidos")
                        Spacer()
                        Text("\(engine.learnedSegments.count)")
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Status do barômetro")
                        Spacer()
                        Text(engine.sensorManager.barometerActive ? "Ativo (CoreMotion)" : "Indisponível / Fallback GPS")
                            .foregroundColor(engine.sensorManager.barometerActive ? .green : .yellow)
                    }

                    HStack {
                        Text("Picos de pressão de cabine filtrados")
                        Spacer()
                        Text("\(engine.sensorManager.cabinSpikeRejectedCount)")
                            .foregroundColor(.secondary)
                    }
                }

                Section("Dados e Backup") {
                    Button {
                        if let url = StorageManager.shared.exportCSV(segments: engine.learnedSegments) {
                            exportURL = url
                            showShareSheet = true
                        }
                    } label: {
                        Label("Exportar trechos aprendidos (.CSV)", systemImage: "square.and.arrow.up")
                    }
                    .disabled(engine.learnedSegments.isEmpty)

                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("Apagar todas as rotas aprendidas", systemImage: "trash")
                    }
                    .disabled(engine.learnedSegments.isEmpty)
                }

                Section("Sobre") {
                    Text("Mapa base: © OpenStreetMap contributors. O barômetro mede apenas variações relativas (Δh) por trecho direcional, descartando mudanças climáticas e picos de pressão interna da cabine.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Configurações")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        engine.updateSettings(draft)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                draft = engine.settings
            }
            .alert("Apagar dados aprendidos?", isPresented: $showClearConfirm) {
                Button("Apagar tudo", role: .destructive) {
                    engine.clearAllLearnedData()
                }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Todos os segmentos barométricos salvos no iPhone serão removidos.")
            }
            .sheet(isPresented: $showShareSheet) {
                if let url = exportURL {
                    ShareSheet(items: [url])
                }
            }
        }
    }
}
