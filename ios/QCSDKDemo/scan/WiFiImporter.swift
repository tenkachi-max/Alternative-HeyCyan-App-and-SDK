//
//  WiFiImporter.swift
//  Importa fotos y videos en calidad completa usando la red Wi-Fi de los lentes.
//
//  Flujo: Bluetooth → los lentes encienden su Wi-Fi y entregan nombre/clave →
//  el iPhone se une (automático si se puede, o con la guía) → se lee
//  http://<ip>/files/media.config → se descargan los archivos → se apaga el Wi-Fi.
//

import SwiftUI
import NetworkExtension
import Network

final class WiFiImporter: ObservableObject {
    enum Phase: Equatable {
        case idle
        case takingPhoto
        case preparing
        case waitingForWiFi
        case downloading(done: Int, total: Int, name: String)
        case finishing
        case finished(imported: Int)
        case hdReady
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var ssid: String = ""
    @Published var password: String = ""
    @Published var progress: Double = 0
    @Published var hdImage: UIImage?
    @Published var hdData: Data?
    @Published var lastImported: [GalleryItem] = []

    private var onlyLatestPhoto = false
    private var glassesIP: String?
    private var pollTimer: Timer?
    private var pollStarted = Date()
    private var cancelled = false
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private var hub: GlassesHub { GlassesHub.shared() }

    // MARK: Inicio

    func start(onlyLatestPhoto: Bool) {
        cancelled = false
        self.onlyLatestPhoto = onlyLatestPhoto
        hdImage = nil
        hdData = nil
        lastImported = []
        progress = 0
        guard hub.state == .connected else {
            phase = .failed("Conecta los lentes por Bluetooth primero.")
            return
        }
        // Si viene llegando una foto de IA por Bluetooth, esperar a que termine: sacar otra foto o
        // encender el Wi-Fi a la mitad la corta y llega dañada (franjas, mezclada).
        waitWhilePhotoInTransit(attempt: 0) { [weak self] in
            guard let self = self, !self.cancelled else { return }
            if onlyLatestPhoto {
                // Foto HD: primero sacar una foto normal (8 MP) y luego traerla por Wi-Fi.
                self.takeHDPhoto(attempt: 0)
            } else {
                self.openWiFi()
            }
        }
    }

    private func waitWhilePhotoInTransit(attempt: Int, then next: @escaping () -> Void) {
        guard hub.photoInTransit, attempt < 40 else { next(); return }
        if attempt == 0 { hub.logEvent("Foto HD/importar: se espera que termine la foto de IA en camino") }
        phase = .preparing
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.waitWhilePhotoInTransit(attempt: attempt + 1, then: next)
        }
    }

    /// Saca la foto HD. Si los lentes están ocupados (por ejemplo, con el Wi-Fi de un intento
    /// anterior todavía encendido), apaga el Wi-Fi y reintenta.
    private func takeHDPhoto(attempt: Int) {
        phase = .takingPhoto
        let before = hub.photoCount
        hub.takePhoto { [weak self] ok, mode in
            guard let self = self, !self.cancelled else { return }
            if ok {
                self.waitForNewPhoto(previousCount: before, attempt: 0)
            } else if attempt < 2 {
                self.hub.stopWiFiTransfer()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { self.takeHDPhoto(attempt: attempt + 1) }
            } else {
                self.phase = .failed("Los lentes están ocupados y no pudieron sacar la foto. Espera unos segundos e intenta de nuevo.")
            }
        }
    }

    private func waitForNewPhoto(previousCount: Int, attempt: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self, !self.cancelled else { return }
            if self.hub.photoCount > previousCount || attempt >= 8 {
                // Dar un momento a los lentes para terminar de guardar la foto.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.openWiFi() }
            } else {
                self.waitForNewPhoto(previousCount: previousCount, attempt: attempt + 1)
            }
        }
    }

    private func openWiFi() {
        phase = .preparing
        hub.openWiFiTransfer { [weak self] ssid, password, error in
            guard let self = self, !self.cancelled else { return }
            if let error = error {
                self.phase = .failed(error)
                return
            }
            self.ssid = ssid ?? ""
            self.password = password ?? ""
            self.hub.fetchGlassesIP { ip in self.glassesIP = ip }
            self.tryAutomaticJoin()
            self.phase = .waitingForWiFi
            self.startPolling()
        }
    }

    /// Con una cuenta de desarrollador pagada esto conecta solo; con la gratuita falla y se usa la guía.
    private func tryAutomaticJoin() {
        guard !ssid.isEmpty else { return }
        let config = password.isEmpty
            ? NEHotspotConfiguration(ssid: ssid)
            : NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        config.joinOnce = true
        NEHotspotConfigurationManager.shared.apply(config) { error in
            if let error = error { NSLog("[WiFiImporter] conexión automática no disponible: \(error.localizedDescription)") }
        }
    }

    // MARK: Esperar la red de los lentes

    private func candidateIPs() -> [String] {
        var list: [String] = []
        if let ip = glassesIP { list.append(ip) }
        for ip in ["192.168.31.1", "192.168.4.1", "192.168.43.1", "192.168.1.1"] where !list.contains(ip) { list.append(ip) }
        return list
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollStarted = Date()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in self?.pollOnce() }
        pollOnce()
    }

    private var probing = false

    private func pollOnce() {
        guard !cancelled, phase == .waitingForWiFi, !probing else { return }
        if Date().timeIntervalSince(pollStarted) > 240 {
            pollTimer?.invalidate()
            hub.stopWiFiTransfer()
            phase = .failed("No se encontró la red de los lentes. Revisa que estés conectado a \"\(ssid)\" e inténtalo de nuevo.")
            return
        }
        if glassesIP == nil { hub.fetchGlassesIP { [weak self] ip in self?.glassesIP = ip } }
        probing = true
        probe(ips: candidateIPs(), index: 0)
    }

    private func probe(ips: [String], index: Int) {
        guard index < ips.count, !cancelled else { probing = false; return }
        let ip = ips[index]
        guard let url = URL(string: "http://\(ip)/files/media.config") else { probe(ips: ips, index: index + 1); return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 1.5
        session.dataTask(with: request) { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let http = response as? HTTPURLResponse, http.statusCode == 200, let data = data {
                    self.probing = false
                    self.pollTimer?.invalidate()
                    self.glassesIP = ip
                    self.handleManifest(data)
                } else {
                    self.probe(ips: ips, index: index + 1)
                }
            }
        }.resume()
    }

    // MARK: Descarga

    private func handleManifest(_ data: Data) {
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        let all = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .map { ($0 as NSString).lastPathComponent }
        // Para el registro: qué tipos de archivo tienen los lentes (así se ven las grabaciones de audio).
        var counts: [String: Int] = [:]
        for n in all { counts[(n as NSString).pathExtension.lowercased(), default: 0] += 1 }
        hub.logEvent("Archivos en los lentes: " + counts.sorted { $0.key < $1.key }.map { "\($0.value) .\($0.key)" }.joined(separator: ", "))
        let names = all.filter { GalleryStore.kind(for: $0) != nil }
        let recordings = onlyLatestPhoto ? [] : all.filter { RecordingStore.isAudio($0) && !RecordingStore.shared.contains($0) }

        var toDownload: [String]
        if onlyLatestPhoto {
            let photos = names.filter { GalleryStore.kind(for: $0) == .photo }
            // La foto más reciente: la de nombre "mayor" (los lentes los numeran por fecha) o la última de la lista.
            let latest = photos.max { a, b in a.compare(b, options: .numeric) == .orderedAscending } ?? photos.last
            toDownload = latest.map { [$0] } ?? []
        } else {
            toDownload = names.filter { !GalleryStore.shared.contains($0) } + recordings
        }

        if toDownload.isEmpty {
            finish(imported: 0)
            return
        }
        download(toDownload, index: 0)
    }

    private func download(_ names: [String], index: Int) {
        guard !cancelled else { return }
        guard index < names.count, let ip = glassesIP else {
            finish(imported: lastImported.count)
            return
        }
        let name = names[index]
        phase = .downloading(done: index, total: names.count, name: name)
        withAnimation(.easeOut) { progress = Double(index) / Double(max(1, names.count)) }

        guard let url = URL(string: "http://\(ip)/files/\(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name)") else {
            download(names, index: index + 1)
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        session.downloadTask(with: request) { [weak self] temp, response, error in
            guard let self = self else { return }
            var item: GalleryItem?
            var data: Data?
            if let temp = temp, (response as? HTTPURLResponse)?.statusCode == 200 {
                if self.onlyLatestPhoto { data = try? Data(contentsOf: temp) }
                if RecordingStore.isAudio(name) {
                    RecordingStore.shared.add(downloadedFile: temp, named: name)
                } else {
                    item = GalleryStore.shared.add(downloadedFile: temp, named: name)
                }
            }
            DispatchQueue.main.async {
                if let item = item { self.lastImported.append(item) }
                if self.onlyLatestPhoto, let data = data {
                    self.hdData = data
                    self.hdImage = UIImage(data: data)
                }
                self.download(names, index: index + 1)
            }
        }.resume()
    }

    private func finish(imported: Int) {
        phase = .finishing
        withAnimation(.easeOut) { progress = 1 }
        hub.stopWiFiTransfer()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if self.onlyLatestPhoto {
                self.phase = self.hdData != nil ? .hdReady : .failed("No se encontró la foto nueva en los lentes.")
            } else {
                self.phase = .finished(imported: imported)
            }
        }
    }

    func cancel() {
        cancelled = true
        pollTimer?.invalidate()
        if phase != .idle && phase != .hdReady {
            hub.stopWiFiTransfer()
        }
    }

    // MARK: Internet de vuelta

    /// Después de apagar la red de los lentes, espera a que el iPhone vuelva a tener internet.
    static func waitForInternet(timeout: TimeInterval = 25, completion: @escaping (Bool) -> Void) {
        let started = Date()
        func attempt() {
            var request = URLRequest(url: URL(string: "https://api.anthropic.com/")!)
            request.httpMethod = "HEAD"
            request.timeoutInterval = 3
            URLSession.shared.dataTask(with: request) { _, response, _ in
                if response != nil {
                    DispatchQueue.main.async { completion(true) }
                } else if Date().timeIntervalSince(started) > timeout {
                    DispatchQueue.main.async { completion(false) }
                } else {
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { attempt() }
                }
            }.resume()
        }
        attempt()
    }
}

// MARK: - Hoja de importación (y Foto HD)

struct ImportSheet: View {
    let onlyLatestForHD: Bool
    @StateObject private var importer = WiFiImporter()
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var assistant: AssistantModel
    @Environment(\.presentationMode) private var presentationMode
    @State private var copied = false
    @State private var question = ""
    @State private var sending = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 22) {
                    header
                    content
                }
                .frame(maxWidth: .infinity)
                .padding(20)
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: importer.phase)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(onlyLatestForHD ? "Foto HD" : "Importar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { importer.cancel(); presentationMode.wrappedValue.dismiss() }
                }
            }
        }
        .lentesSheet()
        .onAppear { if importer.phase == .idle { importer.start(onlyLatestPhoto: onlyLatestForHD) } }
        .onDisappear { importer.cancel() }
    }

    private var header: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.18)).frame(width: 96, height: 96)
                Image(systemName: headerIcon).font(.system(size: 38, weight: .semibold)).foregroundColor(Theme.accent)
            }
            Text(headerTitle).font(.system(size: 22, weight: .bold)).multilineTextAlignment(.center)
            if !headerSubtitle.isEmpty {
                Text(headerSubtitle).font(.system(size: 15)).foregroundColor(Theme.textSecondary).multilineTextAlignment(.center)
            }
        }
    }

    private var headerIcon: String {
        switch importer.phase {
        case .takingPhoto: return "camera.fill"
        case .waitingForWiFi: return "wifi"
        case .downloading, .finishing: return "arrow.down.circle.fill"
        case .finished, .hdReady: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        default: return "antenna.radiowaves.left.and.right"
        }
    }

    private var headerTitle: String {
        switch importer.phase {
        case .idle, .preparing: return "Activando el Wi-Fi de los lentes…"
        case .takingPhoto: return "Tomando la foto…"
        case .waitingForWiFi: return "Conéctate al Wi-Fi de los lentes"
        case .downloading(let done, let total, _): return total > 1 ? "Importando \(done + 1) de \(total)" : "Descargando…"
        case .finishing: return "Terminando…"
        case .finished(let n): return n == 0 ? "Todo al día" : "\(n) \(n == 1 ? "archivo importado" : "archivos importados")"
        case .hdReady: return "Foto en alta calidad lista"
        case .failed: return "No se pudo completar"
        }
    }

    private var headerSubtitle: String {
        switch importer.phase {
        case .waitingForWiFi: return "Es solo un momento. La app sigue sola apenas te conectes."
        case .downloading(_, _, let name): return name
        case .finished(let n): return n == 0 ? "No hay archivos nuevos en los lentes." : "Ya están en tu galería."
        case .failed(let message): return message
        default: return ""
        }
    }

    @ViewBuilder
    private var content: some View {
        switch importer.phase {
        case .waitingForWiFi:
            wifiGuide
        case .downloading, .finishing:
            ProgressView(value: importer.progress).tint(Theme.accent).padding(.horizontal, 8)
        case .finished:
            if !importer.lastImported.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(importer.lastImported) { item in GalleryThumb(item: item).aspectRatio(1, contentMode: .fit) }
                }
            }
            Button("Ver galería") {
                router.tab = .gallery
                presentationMode.wrappedValue.dismiss()
            }.buttonStyle(PillButtonStyle())
        case .hdReady:
            hdQuestion
        case .failed:
            Button("Reintentar") { importer.start(onlyLatestPhoto: onlyLatestForHD) }.buttonStyle(PillButtonStyle())
        default:
            ProgressView().scaleEffect(1.3).padding()
        }
    }

    private var wifiGuide: some View {
        VStack(alignment: .leading, spacing: 14) {
            GuideStep(number: 1, text: "Copia la clave del Wi-Fi de tus lentes.")
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Red").font(.system(size: 12)).foregroundColor(Theme.textSecondary)
                    Text(importer.ssid.isEmpty ? "—" : importer.ssid).font(.system(size: 17, weight: .semibold))
                    Text("Clave").font(.system(size: 12)).foregroundColor(Theme.textSecondary).padding(.top, 4)
                    Text(importer.password.isEmpty ? "(sin clave)" : importer.password).font(.system(size: 17, weight: .semibold, design: .monospaced))
                }
                Spacer()
                Button {
                    UIPasteboard.general.string = importer.password
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    withAnimation { copied = true }
                } label: {
                    Label(copied ? "Copiada" : "Copiar", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Theme.accent).clipShape(Capsule())
                }
            }
            .card()
            GuideStep(number: 2, text: "Abre Ajustes → Wi-Fi, elige \"\(importer.ssid)\" y pega la clave.")
            Button {
                UIPasteboard.general.string = importer.password
                // Intenta abrir directo la sección Wi-Fi; si iOS no lo permite, abre Ajustes.
                UIApplication.shared.open(URL(string: "App-Prefs:WIFI")!, options: [:]) { ok in
                    if !ok, let settings = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(settings)
                    }
                }
            } label: { Label("Abrir Ajustes", systemImage: "gear") }
            .buttonStyle(PillButtonStyle())
            GuideStep(number: 3, text: "Vuelve a esta app: la descarga empieza sola. iOS recordará la red para la próxima vez.")
            HStack(spacing: 10) {
                ProgressView()
                Text("Buscando los lentes en la red…").font(.system(size: 14)).foregroundColor(Theme.textSecondary)
            }.frame(maxWidth: .infinity)
        }
    }

    private var hdQuestion: some View {
        VStack(spacing: 14) {
            if let image = importer.hdImage {
                Image(uiImage: image).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .transition(.scale.combined(with: .opacity))
                Text("\(Int(image.size.width * image.scale))×\(Int(image.size.height * image.scale)) px")
                    .font(.system(size: 12)).foregroundColor(Theme.textSecondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(["¿Qué es esto?", "Tradúcelo al español", "Lee todo el texto", "¿Qué ingredientes tiene?", "¿Qué modelo es?"], id: \.self) { chip in
                        Button(chip) { question = chip }
                            .font(.system(size: 14, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Theme.cardHigh).clipShape(Capsule())
                            .foregroundColor(.white)
                    }
                }
            }
            HStack {
                TextField("Pregunta sobre la foto…", text: $question)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .background(Theme.cardHigh).clipShape(Capsule())
                Button { sendHD(byVoice: false) } label: {
                    Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold))
                        .frame(width: 44, height: 44).background(Theme.accent).clipShape(Circle())
                }
                .disabled(sending)
            }
            Button { sendHD(byVoice: true) } label: { Label("Preguntar con la voz (por los lentes)", systemImage: "mic.fill") }
                .buttonStyle(PillButtonStyle(filled: false))
                .disabled(sending)
            if sending {
                HStack(spacing: 8) { ProgressView(); Text("Volviendo a internet…").foregroundColor(Theme.textSecondary) }
            }
        }
    }

    private func sendHD(byVoice: Bool) {
        guard let data = importer.hdData else { return }
        sending = true
        let prepared = ImageTools.preparedForAPI(data)
        let text = question
        // La red de los lentes ya se apagó: esperar a que el iPhone recupere internet.
        WiFiImporter.waitForInternet { _ in
            sending = false
            if byVoice {
                ClaudeBridge.shared().askByVoice(image: prepared)
            } else {
                assistant.ask(text, image: prepared, speak: true)
            }
            router.tab = .assistant
            presentationMode.wrappedValue.dismiss()
        }
    }
}

struct GuideStep: View {
    let number: Int
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)").font(.system(size: 14, weight: .bold))
                .frame(width: 26, height: 26).background(Theme.accent).clipShape(Circle())
            Text(text).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
        }
    }
}
