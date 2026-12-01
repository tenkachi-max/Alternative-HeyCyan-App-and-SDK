//
//  RecordingsView.swift
//  Lista de grabaciones de audio de los lentes, con su resumen y transcripción.
//

import SwiftUI
import AVFoundation

struct RecordingsView: View {
    @ObservedObject var store = RecordingStore.shared
    @Environment(\.presentationMode) private var presentationMode
    @State private var autoImport = AutoRecordingImporter.enabled

    private func dateText(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_CL")
        f.dateFormat = "EEEE d 'de' MMMM, HH:mm"
        return f.string(from: d).capitalized
    }

    var body: some View {
        NavigationView {
            List {
                Section(footer: Text("Cuando terminas de grabar, la app baja la grabación sola por el Wi-Fi de los lentes (unos segundos sin internet por Wi-Fi; los datos móviles siguen funcionando). Si la app está cerrada, la baja al abrirla. No interrumpe al asistente.")) {
                    Toggle("Bajar las grabaciones solas", isOn: $autoImport)
                        .tint(Theme.accent)
                        .onChange(of: autoImport) { AutoRecordingImporter.enabled = $0 }
                }
                Section(footer: Text("Mantén presionado el botón superior de los lentes para grabar solo audio. Después ve a Galería → Importar desde los lentes: la grabación se baja, se transcribe en el iPhone y la IA hace un resumen. También puedes preguntarle, por ejemplo: \"¿qué se acordó en la reunión de hoy?\".")) {
                    if store.items.isEmpty {
                        Text("Todavía no hay grabaciones.").foregroundColor(Theme.textSecondary)
                    }
                    ForEach(store.items) { rec in
                        NavigationLink(destination: RecordingDetailView(recordingID: rec.id)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rec.title.isEmpty ? "Grabación" : rec.title).font(.system(size: 16, weight: .semibold))
                                Text(dateText(rec.date) + (rec.seconds > 0 ? " · \(Int(rec.seconds) / 60):" + String(format: "%02d", Int(rec.seconds) % 60) : ""))
                                    .font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                                switch rec.status {
                                case .pending: Text("En espera…").font(.system(size: 13)).foregroundColor(.orange)
                                case .processing: Text(rec.step.isEmpty ? "Procesando…" : rec.step).font(.system(size: 13)).foregroundColor(Theme.accent)
                                case .failed: Text(rec.error).font(.system(size: 13)).foregroundColor(.red).lineLimit(2)
                                case .ready:
                                    if !rec.summary.isEmpty {
                                        Text(rec.summary).font(.system(size: 13)).foregroundColor(.white.opacity(0.8)).lineLimit(2)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets.sorted(by: >) where i < store.items.count { store.delete(store.items[i]) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Grabaciones")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct RecordingDetailView: View {
    let recordingID: String
    @ObservedObject var store = RecordingStore.shared
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var showShare = false

    private var rec: Recording? { store.items.first { $0.id == recordingID } }

    var body: some View {
        ScrollView {
            if let rec = rec {
                VStack(alignment: .leading, spacing: 16) {
                    Text(rec.title.isEmpty ? "Grabación" : rec.title).font(.system(size: 24, weight: .bold))
                    HStack(spacing: 12) {
                        Button { togglePlay(rec) } label: {
                            Label(playing ? "Pausar" : "Escuchar", systemImage: playing ? "pause.fill" : "play.fill")
                        }
                        .buttonStyle(PillButtonStyle())
                        .disabled(rec.playableFile.isEmpty)
                        Button { showShare = true } label: { Label("Compartir", systemImage: "square.and.arrow.up") }
                            .buttonStyle(PillButtonStyle(filled: false))
                            .disabled(rec.transcript.isEmpty && rec.summary.isEmpty)
                    }
                    if rec.status == .processing || rec.status == .pending {
                        HStack(spacing: 8) { ProgressView(); Text(rec.step.isEmpty ? "En espera…" : rec.step).foregroundColor(Theme.textSecondary) }
                    }
                    if rec.status == .failed {
                        Text(rec.error).foregroundColor(.red)
                    }
                    if !rec.summary.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Resumen").font(.system(size: 15, weight: .semibold)).foregroundColor(Theme.textSecondary)
                            Text(rec.summary).font(.system(size: 16)).textSelection(.enabled)
                        }
                        .card()
                    }
                    if !rec.transcript.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Transcripción").font(.system(size: 15, weight: .semibold)).foregroundColor(Theme.textSecondary)
                            Text(rec.transcript).font(.system(size: 15)).textSelection(.enabled)
                        }
                        .card()
                    }
                    if rec.status == .ready || rec.status == .failed {
                        Button { store.reprocess(rec) } label: { Label("Volver a procesar", systemImage: "arrow.clockwise") }
                            .buttonStyle(PillButtonStyle(filled: false))
                    }
                    if !rec.method.isEmpty {
                        Text("Audio: \(rec.method)").font(.system(size: 12)).foregroundColor(Theme.textSecondary)
                    }
                }
                .padding(16)
                .sheet(isPresented: $showShare) {
                    ShareSheet(items: [(rec.title.isEmpty ? "Grabación" : rec.title) + "\n\n" + rec.summary + "\n\nTranscripción:\n" + rec.transcript])
                }
            } else {
                Text("La grabación ya no existe.").foregroundColor(Theme.textSecondary).padding()
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { player?.stop(); playing = false }
    }

    private func togglePlay(_ rec: Recording) {
        if playing { player?.pause(); playing = false; return }
        if player == nil {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try? AVAudioSession.sharedInstance().setActive(true)
            player = try? AVAudioPlayer(contentsOf: store.url(for: rec.playableFile))
        }
        playing = player?.play() ?? false
    }
}
