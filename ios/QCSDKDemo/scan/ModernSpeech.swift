//
//  ModernSpeech.swift
//  Reconocimiento de voz nuevo de Apple (iOS 26: SpeechAnalyzer + SpeechTranscriber), todo en el
//  iPhone. ClaudeBridge lo usa en vez de SFSpeechRecognizer si está activo "Motor de voz nuevo"
//  (Ajustes → Asistente). Recibe los mismos trozos de audio (micrófono o voz por datos de los
//  lentes), los convierte al formato que pide el modelo y avisa el texto a medida que lo entiende.
//
//  Solo existe en la compilación con Xcode 26 (TestFlight). Con Xcode 16 (Sideloadly) queda como
//  "no disponible" y la app usa el reconocimiento de siempre.
//

import Foundation
import AVFoundation
import Speech

final class ModernSpeech: NSObject, LentesSpeechEngine {
    static let shared = ModernSpeech()

    private let lock = NSLock()
    private var session: AnyObject?

    var engineAvailable: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

    func start(words: [String], onText: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
        stop()
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let s = ModernSession(onText: onText, onError: onError)
            lock.lock(); session = s; lock.unlock()
            s.start(words: words)
            return
        }
        #endif
        DispatchQueue.main.async { onError("necesita iOS 26 y la versión de TestFlight") }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            lock.lock(); let s = session as? ModernSession; lock.unlock()
            s?.append(buffer)
        }
        #endif
    }

    func stop() {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            lock.lock(); let s = session as? ModernSession; session = nil; lock.unlock()
            s?.stop()
        }
        #endif
    }

    /// Deja listo el idioma (lo descarga si falta). Devuelve un texto para mostrar en Ajustes.
    func prepare(completion: @escaping (String) -> Void) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Task {
                let message = await ModernSession.prepareAssets()
                DispatchQueue.main.async { completion(message) }
            }
            return
        }
        #endif
        completion("Necesita iOS 26 y la versión de TestFlight.")
    }
}

#if compiler(>=6.2)

@available(iOS 26.0, *)
private final class ModernSession {
    private let onText: (String) -> Void
    private let onError: (String) -> Void
    private let lock = NSLock()

    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var targetFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var pending: [AVAudioPCMBuffer] = []
    private var analyzer: SpeechAnalyzer?
    private var setupTask: Task<Void, Never>?
    private var resultsTask: Task<Void, Never>?
    private var stopped = false
    private var failed = false
    private var finalized = ""
    private var volatileText = ""

    init(onText: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
        self.onText = onText
        self.onError = onError
    }

    static let chileanSpanish = Locale(identifier: "es_CL")

    static func makeTranscriber() async -> SpeechTranscriber? {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: chileanSpanish) else { return nil }
        return SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                 reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    static func prepareAssets() async -> String {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: chileanSpanish) else {
            return "Este iPhone no tiene el español para el motor nuevo."
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults], attributeOptions: [])
        let status = await AssetInventory.status(forModules: [transcriber])
        if status == .installed { return "Listo (español \(locale.identifier))." }
        if status == .unsupported { return "Este iPhone no puede usar el motor nuevo." }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
            return "Listo: se descargó el español (\(locale.identifier))."
        } catch {
            return "No se pudo descargar el idioma: \(error.localizedDescription)"
        }
    }

    func start(words: [String]) {
        setupTask = Task { [weak self] in await self?.setUp(words: words) }
    }

    private func setUp(words: [String]) async {
        guard let transcriber = await ModernSession.makeTranscriber() else { fail("el español no está disponible"); return }
        let status = await AssetInventory.status(forModules: [transcriber])
        guard status == .installed else {
            if status != .unsupported {
                // Se descarga para la próxima vez; esta pregunta usa el reconocimiento de siempre.
                Task { _ = await ModernSession.prepareAssets() }
                fail("el idioma todavía se está descargando")
            } else {
                fail("este iPhone no lo soporta")
            }
            return
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: nil)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            fail("sin formato de audio compatible"); return
        }
        if !words.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = words
            try? await analyzer.setContext(context)
        }
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    self?.handle(text: String(result.text.characters), isFinal: result.isFinal)
                }
            } catch {
                self?.fail(error.localizedDescription)
            }
        }
        do {
            try await analyzer.start(inputSequence: stream)
        } catch {
            continuation.finish()
            fail(error.localizedDescription)
            return
        }

        lock.lock()
        if stopped {
            lock.unlock()
            continuation.finish()
            await analyzer.cancelAndFinishNow()
            return
        }
        self.analyzer = analyzer
        self.targetFormat = format
        self.continuation = continuation
        // Lo que se habló mientras se preparaba el modelo (sin esto se perdía el comienzo).
        for buffer in pending { feedLocked(buffer) }
        pending.removeAll()
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        if stopped { return }
        if continuation == nil {
            if pending.count < 800, let copy = Self.copy(buffer) { pending.append(copy) }
            return
        }
        feedLocked(buffer)
    }

    /// Convierte y entrega un trozo (con el candado tomado).
    private func feedLocked(_ buffer: AVAudioPCMBuffer) {
        guard let format = targetFormat, let continuation = continuation,
              let converted = convert(buffer, to: format) else { return }
        continuation.yield(AnalyzerInput(buffer: converted))
    }

    private func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return Self.copy(buffer) }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
        }
        guard let converter = converter else { return nil }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 512)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if given {
                inputStatus.pointee = .noDataNow
                return nil
            }
            given = true
            inputStatus.pointee = .haveData
            return buffer
        }
        if status == .error || output.frameLength == 0 { return nil }
        return output
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: max(buffer.frameLength, 1)) else { return nil }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for i in 0..<min(source.count, target.count) {
            guard let from = source[i].mData, let to = target[i].mData else { continue }
            memcpy(to, from, Int(min(source[i].mDataByteSize, target[i].mDataByteSize)))
        }
        return copy
    }

    private func handle(text: String, isFinal: Bool) {
        lock.lock()
        if isFinal {
            finalized = Self.join(finalized, text)
            volatileText = ""
        } else {
            volatileText = text
        }
        let full = Self.join(finalized, volatileText)
        let done = stopped
        lock.unlock()
        if done || full.isEmpty { return }
        DispatchQueue.main.async { self.onText(full) }
    }

    private static func join(_ a: String, _ b: String) -> String {
        let x = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let y = b.trimmingCharacters(in: .whitespacesAndNewlines)
        if x.isEmpty { return y }
        if y.isEmpty { return x }
        return x + " " + y
    }

    private func fail(_ reason: String) {
        lock.lock()
        let skip = stopped || failed
        failed = true
        lock.unlock()
        if skip { return }
        DispatchQueue.main.async { self.onError(reason) }
    }

    func stop() {
        lock.lock()
        if stopped { lock.unlock(); return }
        stopped = true
        let continuation = self.continuation
        let analyzer = self.analyzer
        self.continuation = nil
        self.analyzer = nil
        pending.removeAll()
        lock.unlock()
        continuation?.finish()
        resultsTask?.cancel()
        if let analyzer = analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}

#endif
