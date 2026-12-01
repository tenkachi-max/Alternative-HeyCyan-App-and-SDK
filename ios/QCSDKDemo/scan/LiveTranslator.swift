//
//  LiveTranslator.swift
//  Traducción en vivo: escucha frases en un idioma, las traduce con Claude y
//  las dice por los lentes.
//

import SwiftUI
import Speech
import AVFoundation

struct TranslationLanguage: Identifiable, Hashable {
    let id: String        // código de reconocimiento de voz (es-CL, en-US…)
    let name: String
    let flag: String

    static let all: [TranslationLanguage] = [
        .init(id: "es-CL", name: "Español", flag: "🇨🇱"),
        .init(id: "en-US", name: "Inglés", flag: "🇺🇸"),
        .init(id: "pt-BR", name: "Portugués", flag: "🇧🇷"),
        .init(id: "fr-FR", name: "Francés", flag: "🇫🇷"),
        .init(id: "it-IT", name: "Italiano", flag: "🇮🇹"),
        .init(id: "de-DE", name: "Alemán", flag: "🇩🇪"),
        .init(id: "zh-CN", name: "Chino", flag: "🇨🇳"),
        .init(id: "ja-JP", name: "Japonés", flag: "🇯🇵"),
        .init(id: "ko-KR", name: "Coreano", flag: "🇰🇷"),
    ]
}

struct TranslationLine: Identifiable, Equatable {
    let id = UUID()
    let original: String
    var translation: String
    let from: String
    let to: String
}

final class LiveTranslator: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var source = TranslationLanguage.all[1]
    @Published var target = TranslationLanguage.all[0]
    @Published var running = false
    @Published var partial = ""
    @Published var lines: [TranslationLine] = []
    @Published var speakAloud = true
    @Published var useGlassesMic = false
    @Published var error: String?
    @Published var level: CGFloat = 0

    private var engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silenceTimer: Timer?
    private let synth = AVSpeechSynthesizer()
    private var speaking = false
    private var pendingSegments: [String] = []
    private var translating = false
    private var listenStarted = Date()

    override init() {
        super.init()
        synth.delegate = self
    }

    func swapLanguages() {
        let wasRunning = running
        if wasRunning { stopListening() }
        (source, target) = (target, source)
        partial = ""
        if wasRunning { startListening() }
    }

    // MARK: Control

    func start() {
        error = nil
        guard ClaudeBridge.apiKey() != nil else { error = "Falta la clave de la API (Ajustes)."; return }
        SFSpeechRecognizer.requestAuthorization { status in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                DispatchQueue.main.async {
                    guard status == .authorized, granted else {
                        self.error = "Necesito permiso de micrófono y reconocimiento de voz."
                        return
                    }
                    ClaudeBridge.shared().stop()
                    ClaudeBridge.shared().suspended = true
                    self.running = true
                    // Dejar que el asistente suelte el audio antes de abrir el micrófono.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.startListening() }
                }
            }
        }
    }

    func stop() {
        // Al cerrar la pantalla sin haber empezado, no tocar el audio: el asistente podría estar hablando.
        let wasActive = running || speaking
        running = false
        stopListening()
        guard wasActive else { return }
        synth.stopSpeaking(at: .immediate)
        LensSpeechPlayer.shared().stop()
        speaking = false
        ClaudeBridge.shared().suspended = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        // Micrófono del iPhone + audio en alta calidad por los lentes (A2DP), o micrófono de los lentes (manos libres).
        let options: AVAudioSession.CategoryOptions = useGlassesMic ? [.allowBluetooth, .defaultToSpeaker] : [.allowBluetoothA2DP, .defaultToSpeaker]
        try session.setCategory(.playAndRecord, mode: .default, options: options)
        try session.setActive(true)
        if useGlassesMic, let hfp = session.availableInputs?.first(where: { $0.portType == .bluetoothHFP }) {
            try? session.setPreferredInput(hfp)
        } else if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? session.setPreferredInput(builtIn)
        }
    }

    private func startListening() {
        guard running, !speaking else { return }
        do { try configureSession() } catch {
            self.error = "No pude abrir el micrófono."
            return
        }
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: source.id))
        guard let recognizer = recognizer, recognizer.isAvailable else {
            error = "El reconocimiento de voz en \(source.name) no está disponible ahora."
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        request = req

        engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { error = "No pude abrir el micrófono."; return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            req.append(buffer)
            self?.updateLevel(buffer)
        }
        engine.prepare()
        do { try engine.start() } catch {
            self.error = "No pude abrir el micrófono."
            return
        }
        listenStarted = Date()

        task = recognizer.recognitionTask(with: req) { [weak self] result, err in
            DispatchQueue.main.async {
                // Ignorar avisos de reconocimientos anteriores ya cancelados.
                guard let self = self, self.running, self.request === req else { return }
                if let result = result {
                    self.partial = result.bestTranscription.formattedString
                    self.restartSilenceTimer()
                    if result.isFinal { self.commitSegment() }
                } else if err != nil {
                    // El reconocedor se corta solo cada ~1 minuto (o tras un rato en silencio): reiniciar,
                    // con una pausa si falla de inmediato para no entrar en un ciclo.
                    let quick = Date().timeIntervalSince(self.listenStarted) < 1.5
                    self.commitSegment(restartDelay: quick ? 1.0 : 0)
                }
            }
        }
    }

    private func stopListening() {
        silenceTimer?.invalidate()
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        DispatchQueue.main.async { self.level = 0 }
    }

    private func restartSilenceTimer() {
        silenceTimer?.invalidate()
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in self?.commitSegment() }
    }

    private func updateLevel(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in stride(from: 0, to: n, by: 8) { sum += data[i] * data[i] }
        let rms = sqrt(sum / Float(max(1, n / 8)))
        let value = CGFloat(min(1, rms * 12))
        DispatchQueue.main.async { self.level = self.level * 0.6 + value * 0.4 }
    }

    /// Cierra la frase actual, la traduce y vuelve a escuchar.
    private func commitSegment(restartDelay: TimeInterval = 0) {
        let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        stopListening()
        partial = ""
        if !text.isEmpty {
            pendingSegments.append(text)
            translateNext()
        }
        guard running, !speaking else { return }
        if restartDelay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + restartDelay) { [weak self] in
                guard let self = self, self.running, !self.speaking, self.request == nil else { return }
                self.startListening()
            }
        } else {
            startListening()
        }
    }

    // MARK: Traducción

    private func translateNext() {
        guard !translating, !pendingSegments.isEmpty, let key = ClaudeBridge.apiKey() else { return }
        translating = true
        let text = pendingSegments.removeFirst()
        let from = source, to = target
        var line = TranslationLine(original: text, translation: "…", from: from.name, to: to.name)
        withAnimation(.spring()) { lines.insert(line, at: 0) }

        let body: [String: Any] = [
            "model": "claude-haiku-5-5",
            "max_tokens": 400,
            "system": "Eres un intérprete simultáneo. Traduce del \(from.name) al \(to.name) (si es español, usa español de Chile). Responde solo con la traducción, natural y fiel, sin comillas ni explicaciones. Si el texto viene cortado o con errores de dictado, tradúcelo igual según la intención más probable.",
            "messages": [["role": "user", "content": text]],
        ]
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            var translated = "(no se pudo traducir)"
            if let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let content = json["content"] as? [[String: Any]] {
                let parts = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                if !parts.isEmpty { translated = parts.joined().trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                line.translation = translated
                if let i = self.lines.firstIndex(where: { $0.id == line.id }) {
                    withAnimation(.easeOut) { self.lines[i] = line }
                }
                self.translating = false
                if self.speakAloud && self.running && translated != "(no se pudo traducir)" {
                    self.speak(translated, language: to)
                }
                self.translateNext()
            }
        }.resume()
    }

    private func speak(_ text: String, language: TranslationLanguage) {
        speaking = true
        stopListening()
        let utterance = AVSpeechUtterance(string: text)
        if language.id.hasPrefix("es") {
            utterance.voice = ClaudeBridge.selectedVoice()
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: language.id)
        }
        let rate = AVSpeechUtteranceDefaultSpeechRate * LensSpeechPlayer.speechRateFactor
        utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, rate))
        guard LensSpeechPlayer.enhancedVoice else { synth.speak(utterance); return }
        LensSpeechPlayer.shared().speak(utterance, leadIn: useGlassesMic ? 0.3 : 0.1) { [weak self] played in
            guard let self = self, self.speaking else { return }
            if played {
                self.speaking = false
                if self.running { self.startListening() }
            } else {
                if let again = utterance.copy() as? AVSpeechUtterance { self.synth.speak(again) }  // la voz optimizada falló: usar la normal
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        speaking = false
        if running { startListening() }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        speaking = false
    }
}

// MARK: - Pantalla

struct TranslateView: View {
    @StateObject private var translator = LiveTranslator()
    @Environment(\.presentationMode) private var presentationMode
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Button { translator.stop(); presentationMode.wrappedValue.dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold))
                        .frame(width: 40, height: 40).background(Theme.card).clipShape(Circle())
                }
                Spacer()
                Text("Traducción en vivo").font(.system(size: 17, weight: .semibold))
                Spacer()
                Color.clear.frame(width: 40, height: 40)
            }

            languageBar

            VStack(alignment: .leading, spacing: 10) {
                Text(translator.running ? "Escuchando en \(translator.source.name)…" : "Toca el botón para empezar")
                    .font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                Text(translator.partial.isEmpty ? " " : translator.partial)
                    .font(.system(size: 22, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(.easeOut(duration: 0.15), value: translator.partial)
            }
            .frame(minHeight: 90, alignment: .top)
            .card()

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 10) {
                    ForEach(translator.lines) { line in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(line.original).font(.system(size: 14)).foregroundColor(Theme.textSecondary)
                            Text(line.translation).font(.system(size: 19, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .card(padding: 14)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }

            if let error = translator.error {
                Text(error).font(.system(size: 14)).foregroundColor(.orange).multilineTextAlignment(.center)
            }

            HStack(spacing: 18) {
                Toggle(isOn: $translator.speakAloud) { Label("Voz", systemImage: "speaker.wave.2.fill") }
                    .toggleStyle(.button).tint(Theme.accent)
                micButton
                Toggle(isOn: $translator.useGlassesMic) { Label("Mic lentes", systemImage: "eyeglasses") }
                    .toggleStyle(.button).tint(Theme.accent)
                    .disabled(translator.running)
            }
        }
        .padding(16)
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .accentColor(Theme.accent)
        .onDisappear { translator.stop() }
    }

    private var languageBar: some View {
        HStack(spacing: 10) {
            languageMenu(selection: $translator.source)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring()) { translator.swapLanguages() }
            } label: {
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 16, weight: .bold))
                    .frame(width: 42, height: 42).background(Theme.accent).clipShape(Circle())
            }
            languageMenu(selection: $translator.target)
        }
    }

    private func languageMenu(selection: Binding<TranslationLanguage>) -> some View {
        Menu {
            ForEach(TranslationLanguage.all) { lang in
                Button("\(lang.flag) \(lang.name)") { selection.wrappedValue = lang }
            }
        } label: {
            HStack {
                Text(selection.wrappedValue.flag)
                Text(selection.wrappedValue.name).font(.system(size: 16, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Theme.card).clipShape(Capsule())
        }
        .disabled(translator.running)
    }

    private var micButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if translator.running { translator.stop() } else { translator.start() }
        } label: {
            ZStack {
                Circle().fill(Theme.aiGradient).frame(width: 78, height: 78)
                    .scaleEffect(translator.running ? 1 + translator.level * 0.35 : 1)
                    .animation(.easeOut(duration: 0.1), value: translator.level)
                Circle().stroke(Color.white.opacity(0.25), lineWidth: 2).frame(width: 92, height: 92)
                    .scaleEffect(pulse && translator.running ? 1.15 : 1)
                    .opacity(translator.running ? 1 : 0)
                Image(systemName: translator.running ? "stop.fill" : "mic.fill").font(.system(size: 28, weight: .bold)).foregroundColor(.white)
            }
        }
        .onAppear { withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { pulse = true } }
    }
}
