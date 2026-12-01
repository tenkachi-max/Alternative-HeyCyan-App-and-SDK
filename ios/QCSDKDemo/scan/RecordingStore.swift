//
//  RecordingStore.swift
//  Grabaciones de audio de los lentes (mantener presionado el botón superior).
//
//  Flujo: se bajan por Wi-Fi junto con las fotos (WiFiImporter) → se convierten a un audio que iOS
//  entiende (RecordingDecoder; los lentes las guardan como .opus) → se transcriben en el iPhone
//  (SFSpeechRecognizer, sin límite de largo) → la IA hace un título y un resumen → quedan en
//  Documents/Grabaciones con un índice (indice.json). La IA puede buscar en ellas
//  (herramienta buscar_grabaciones).
//

import Foundation
import AVFoundation
import Speech
import UserNotifications

struct Recording: Identifiable, Codable, Equatable {
    enum Status: String, Codable { case pending, processing, ready, failed }
    let id: String              // nombre del archivo en los lentes
    var date: Date
    var seconds: Double = 0
    var status: Status = .pending
    var step: String = ""       // qué está haciendo ahora (para la pantalla)
    var title: String = ""
    var summary: String = ""
    var transcript: String = ""
    var method: String = ""     // cómo se pudo leer el audio
    var error: String = ""
    var playableFile: String = ""  // archivo que se puede reproducir (el original o el .caf convertido)
}

final class RecordingStore: ObservableObject {
    static let shared = RecordingStore()

    static let audioExtensions: Set<String> = ["opus", "ogg", "wav", "mp3", "m4a", "aac", "amr", "pcm", "caf"]

    @Published private(set) var items: [Recording] = []   // más reciente primero

    let directory: URL
    private let fm = FileManager.default
    private let indexURL: URL
    private var processing = false

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directory = docs.appendingPathComponent("Grabaciones", isDirectory: true)
        indexURL = directory.appendingPathComponent("indice.json")
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    static func isAudio(_ filename: String) -> Bool {
        audioExtensions.contains((filename as NSString).pathExtension.lowercased())
    }

    func contains(_ filename: String) -> Bool { fm.fileExists(atPath: directory.appendingPathComponent(filename).path) }

    func url(for name: String) -> URL { directory.appendingPathComponent(name) }

    private func log(_ line: String) { GlassesHub.shared().logEvent("Grabaciones: " + line) }

    // MARK: Índice

    private func load() {
        if let data = try? Data(contentsOf: indexURL), let list = try? JSONDecoder().decode([Recording].self, from: data) {
            items = list.filter { fm.fileExists(atPath: url(for: $0.id).path) }
        }
        // Audios bajados antes de que existiera el índice: se agregan para procesarlos.
        let files = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in files where RecordingStore.isAudio(name) && !name.hasSuffix(".caf") && !items.contains(where: { $0.id == name }) {
            items.append(Recording(id: name, date: GalleryStore.date(from: name)))
        }
        // Lo que quedó a medias (la app se cerró) se vuelve a procesar.
        for i in items.indices where items[i].status == .processing { items[i].status = .pending }
        items.sort { $0.date > $1.date }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.processNext() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: indexURL, options: .atomic) }
    }

    private func update(_ id: String, _ change: (inout Recording) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        save()
    }

    // MARK: Agregar

    /// Guarda una grabación recién bajada de los lentes y la pone en la cola para procesarla.
    @discardableResult
    func add(downloadedFile temp: URL, named filename: String) -> URL? {
        let destination = url(for: filename)
        try? fm.removeItem(at: destination)
        do { try fm.moveItem(at: temp, to: destination) } catch {
            do { try fm.copyItem(at: temp, to: destination) } catch { return nil }
        }
        describe(destination)
        DispatchQueue.main.async {
            self.items.removeAll { $0.id == filename }
            self.items.insert(Recording(id: filename, date: GalleryStore.date(from: filename)), at: 0)
            self.items.sort { $0.date > $1.date }
            self.save()
            self.processNext()
        }
        return destination
    }

    /// Tamaño y primeros bytes, para el registro (sirve para entender el formato de los lentes).
    func describe(_ url: URL) {
        let data = (try? Data(contentsOf: url)) ?? Data()
        let head = data.prefix(48).map { String(format: "%02x", $0) }.joined(separator: " ")
        log("\(url.lastPathComponent): \(data.count / 1024) KB · inicio: \(head)")
    }

    func delete(_ rec: Recording) {
        try? fm.removeItem(at: url(for: rec.id))
        if !rec.playableFile.isEmpty, rec.playableFile != rec.id { try? fm.removeItem(at: url(for: rec.playableFile)) }
        items.removeAll { $0.id == rec.id }
        save()
    }

    func reprocess(_ rec: Recording) {
        update(rec.id) { $0.status = .pending; $0.error = ""; $0.step = "" }
        processNext()
    }

    // MARK: Procesar (de a una)

    func processNext() {
        guard !processing, let next = items.last(where: { $0.status == .pending }) else { return }
        processing = true
        let id = next.id
        update(id) { $0.status = .processing; $0.step = "Leyendo el audio…" }
        let source = url(for: id)
        let converted = url(for: (id as NSString).deletingPathExtension + ".caf")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = RecordingDecoder.decode(source, to: converted)
            DispatchQueue.main.async {
                switch result {
                case .failure(let error):
                    self.log("\(id): no se pudo leer el audio (\(error.localizedDescription))")
                    self.finish(id, failed: "No se pudo leer el audio de los lentes (\(error.localizedDescription)). Mira el registro.")
                case .success(let decoded):
                    self.log(String(format: "%@: audio leído (%@), %.0f s", id, decoded.method, decoded.seconds))
                    self.update(id) {
                        $0.method = decoded.method
                        $0.seconds = decoded.seconds
                        $0.playableFile = decoded.playable.lastPathComponent
                        $0.step = "Transcribiendo…"
                    }
                    self.transcribe(id, file: decoded.playable, seconds: decoded.seconds)
                }
            }
        }
    }

    private func finish(_ id: String, failed error: String? = nil) {
        update(id) {
            $0.status = error == nil ? .ready : .failed
            $0.error = error ?? ""
            $0.step = ""
        }
        processing = false
        processNext()
    }

    private func transcribe(_ id: String, file: URL, seconds: Double) {
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "es-CL")) ?? SFSpeechRecognizer(locale: Locale(identifier: "es-ES"))
        guard let recognizer = recognizer else { finish(id, failed: "El reconocimiento de voz en español no está disponible."); return }
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else { self.finish(id, failed: "Falta el permiso de reconocimiento de voz."); return }
                let request = SFSpeechURLRecognitionRequest(url: file)
                // En línea entiende mejor, pero Apple lo corta a ~1 minuto: las grabaciones largas se
                // transcriben en el iPhone (sin límite de largo).
                let online = seconds < 55 && ClaudeBridge.serverRecognition()
                if !online && recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
                self.log("\(id): transcribiendo \(online ? "en línea" : "en el iPhone")")
                if #available(iOS 16.0, *) { request.addsPunctuation = true }
                request.shouldReportPartialResults = false
                request.contextualStrings = VoiceCorrections.shared().preferredWords()
                var done = false
                let task = recognizer.recognitionTask(with: request) { result, error in
                    DispatchQueue.main.async {
                        guard !done else { return }
                        if let result = result, result.isFinal {
                            done = true
                            let text = VoiceCorrections.shared().apply(result.bestTranscription.formattedString)
                            self.log("\(id): transcripción lista (\(text.count) letras)")
                            self.update(id) { $0.transcript = text; $0.step = "Resumiendo con la IA…" }
                            self.summarize(id, transcript: text)
                        } else if let error = error {
                            done = true
                            let ns = error as NSError
                            if ns.code == 1110 || ns.code == 203 {  // no hubo voz
                                self.update(id) { $0.transcript = ""; $0.title = "Grabación sin voz"; $0.summary = "No se reconoció voz en esta grabación." }
                                self.finish(id)
                            } else {
                                self.log("\(id): falló la transcripción (\(ns.domain) \(ns.code))")
                                self.finish(id, failed: "No se pudo transcribir (\(error.localizedDescription)).")
                            }
                        }
                    }
                }
                // Seguro: si el reconocimiento nunca contesta (sin internet, servicio ocupado), no
                // dejar la grabación "procesando" para siempre ni trabar la cola.
                DispatchQueue.main.asyncAfter(deadline: .now() + max(90, seconds * 1.5 + 60)) {
                    guard !done else { return }
                    done = true
                    task.cancel()
                    self.log("\(id): la transcripción no terminó a tiempo")
                    self.finish(id, failed: "La transcripción tardó demasiado. Toca \"Volver a procesar\".")
                }
            }
        }
    }

    private func summarize(_ id: String, transcript: String) {
        guard !transcript.isEmpty else {
            update(id) { $0.title = "Grabación sin voz"; $0.summary = "No se reconoció voz en esta grabación." }
            finish(id)
            return
        }
        guard let key = ClaudeBridge.apiKey() else {
            update(id) { $0.title = "Grabación"; $0.summary = "(Falta la clave de la API para resumir.)" }
            finish(id)
            return
        }
        let date = items.first(where: { $0.id == id })?.date ?? Date()
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_CL")
        f.dateFormat = "EEEE d 'de' MMMM 'de' yyyy, HH:mm"
        let text = transcript.count > 120_000 ? String(transcript.prefix(120_000)) + "…" : transcript
        let system = """
        Resumes grabaciones de audio hechas con unos lentes inteligentes (reuniones, clases, conversaciones o notas de voz), \
        en español de Chile. La transcripción viene de un reconocimiento de voz y puede tener errores: interpreta lo más probable. \
        Responde exactamente con este formato, en texto plano, sin markdown:
        TÍTULO: (máximo 8 palabras)
        RESUMEN: (2 a 5 oraciones)
        PUNTOS CLAVE:
        - (cada punto en una línea; nombres, cifras, fechas y acuerdos exactos)
        PENDIENTES:
        - (tareas o compromisos con responsable y fecha si se mencionan; escribe "Ninguno" si no hay)
        """
        let body: [String: Any] = [
            "model": ClaudeBridge.model(),
            "max_tokens": 1500,
            "system": system,
            "messages": [["role": "user", "content": "Grabación del \(f.string(from: date)).\n\nTranscripción:\n\(text)"]],
        ]
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: request) { data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            var answer = ""
            if let data = data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let content = json["content"] as? [[String: Any]] {
                answer = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            }
            DispatchQueue.main.async {
                guard code == 200, !answer.isEmpty else {
                    self.log("\(id): no se pudo resumir (HTTP \(code)\(error.map { ", " + $0.localizedDescription } ?? ""))")
                    self.update(id) { $0.title = "Grabación"; $0.summary = "(No se pudo hacer el resumen; la transcripción está completa.)" }
                    self.finish(id)
                    return
                }
                var title = "Grabación"
                var lines = answer.components(separatedBy: "\n")
                if let first = lines.first, first.uppercased().hasPrefix("TÍTULO:") || first.uppercased().hasPrefix("TITULO:") {
                    title = first.components(separatedBy: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
                    lines.removeFirst()
                }
                var summary = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if summary.uppercased().hasPrefix("RESUMEN:") { summary = String(summary.dropFirst(8)).trimmingCharacters(in: .whitespaces) }
                self.update(id) { $0.title = title.isEmpty ? "Grabación" : title; $0.summary = summary }
                self.log("\(id): resumen listo («\(title)»)")
                self.notifyReady(title: title)
                self.finish(id)
            }
        }.resume()
    }

    private func notifyReady(title: String) {
        let content = UNMutableNotificationContent()
        content.title = "Grabación lista"
        content.body = title + " · Transcripción y resumen en la Galería → Grabaciones."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: Para la IA

    /// Texto para la herramienta buscar_grabaciones: las grabaciones que coinciden (o las últimas).
    func searchForAssistant(_ query: String) -> String {
        let ready = items.filter { $0.status == .ready }
        if ready.isEmpty {
            return "No hay grabaciones procesadas. Las grabaciones se hacen manteniendo presionado el botón superior de los lentes y se bajan en la app: Galería → Importar desde los lentes."
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_CL")
        f.dateFormat = "EEEE d 'de' MMMM, HH:mm"
        let words = query.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 3 }
        func score(_ r: Recording) -> Int {
            let hay = (r.title + " " + r.summary + " " + r.transcript).lowercased().folding(options: .diacriticInsensitive, locale: nil)
            return words.filter { hay.contains($0) }.count
        }
        let matched: [Recording] = words.isEmpty ? [] : ready.filter { score($0) > 0 }.sorted { score($0) > score($1) }
        let found = matched.isEmpty ? ready : matched
        var out = !matched.isEmpty ? "Grabaciones encontradas:\n"
            : words.isEmpty ? "Grabaciones más recientes:\n"
            : "No hay coincidencias exactas; estas son las grabaciones más recientes:\n"
        for r in found.prefix(4) {
            out += "\n• \(r.title) — \(f.string(from: r.date)), \(Int(r.seconds / 60)) min \(Int(r.seconds) % 60) s\n\(r.summary)\n"
            let excerpt = r.transcript.count > 2500 ? String(r.transcript.prefix(2500)) + "…" : r.transcript
            if !excerpt.isEmpty { out += "Transcripción: \(excerpt)\n" }
        }
        return out
    }
}

// MARK: - Convertir el audio de los lentes

enum RecordingDecoder {
    struct Decoded { let method: String; let seconds: Double; let playable: URL }

    struct DecodeError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Prueba, en orden: lo que iOS abre solo, Ogg Opus, paquetes "bc 59" como la voz por datos, y
    /// paquetes Opus de 40 bytes seguidos (como los otros lentes con chip JieLi).
    static func decode(_ source: URL, to output: URL) -> Result<Decoded, Error> {
        if let file = try? AVAudioFile(forReading: source), file.length > 0 {
            return .success(Decoded(method: "iOS lo abre directo", seconds: Double(file.length) / file.fileFormat.sampleRate, playable: source))
        }
        guard let data = try? Data(contentsOf: source), data.count > 16 else {
            return .failure(DecodeError(message: "el archivo está vacío"))
        }
        let bytes = [UInt8](data)
        var attempts: [String] = []

        if bytes.starts(with: Array("OggS".utf8)) {
            switch decodeOgg(bytes, to: output) {
            case .success(let d): return .success(d)
            case .failure(let e): attempts.append("Ogg: \(e.localizedDescription)")
            }
        }
        if bytes[0] == 0xBC {
            var packets: [[UInt8]] = []
            var i = 0
            while i + 6 <= bytes.count, bytes[i] == 0xBC {
                let len = Int(bytes[i + 2]) | Int(bytes[i + 3]) << 8
                if len == 0 || i + 6 + len > bytes.count { break }
                if bytes[i + 1] == 0x59 { packets.append(Array(bytes[i + 6 ..< i + 6 + len])) }
                i += 6 + len
            }
            if packets.count > 10 {
                switch decodePackets(packets, sampleRate: 16000, channels: 1, framesPerPacket: 320, to: output, method: "paquetes bc 59") {
                case .success(let d): return .success(d)
                case .failure(let e): attempts.append("bc 59: \(e.localizedDescription)")
                }
            }
        }
        for size in [40, 80] {
            let count = bytes.count / size
            guard count > 10 else { continue }
            let packets = (0 ..< count).map { Array(bytes[$0 * size ..< ($0 + 1) * size]) }
            switch decodePackets(packets, sampleRate: 16000, channels: 1, framesPerPacket: 320, to: output, method: "Opus de \(size) bytes") {
            case .success(let d): return .success(d)
            case .failure(let e): attempts.append("\(size) bytes: \(e.localizedDescription)")
            }
        }
        return .failure(DecodeError(message: attempts.isEmpty ? "formato desconocido" : attempts.joined(separator: "; ")))
    }

    /// Ogg Opus: páginas "OggS" → paquetes; el primero es OpusHead (canales), el segundo OpusTags.
    private static func decodeOgg(_ b: [UInt8], to output: URL) -> Result<Decoded, Error> {
        var packets: [[UInt8]] = []
        var current: [UInt8] = []
        var i = 0
        while i + 27 <= b.count, b[i] == 0x4F, b[i + 1] == 0x67, b[i + 2] == 0x67, b[i + 3] == 0x53 {
            let segments = Int(b[i + 26])
            guard i + 27 + segments <= b.count else { break }
            var offset = i + 27 + segments
            for s in 0 ..< segments {
                let len = Int(b[i + 27 + s])
                guard offset + len <= b.count else { break }
                current.append(contentsOf: b[offset ..< offset + len])
                offset += len
                if len < 255 { packets.append(current); current = [] }
            }
            i = offset
        }
        guard packets.count > 2, packets[0].starts(with: Array("OpusHead".utf8)) else {
            return .failure(DecodeError(message: "no es Ogg Opus"))
        }
        let channels = max(1, Int(packets[0].count > 9 ? packets[0][9] : 1))
        let audio = Array(packets.dropFirst(2)).filter { !$0.isEmpty }
        guard let first = audio.first else { return .failure(DecodeError(message: "sin audio")) }
        let frames = opusSamples(first, sampleRate: 48000)
        return decodePackets(audio, sampleRate: 48000, channels: channels, framesPerPacket: frames, to: output, method: "Ogg Opus")
    }

    /// Muestras por paquete según el primer byte (TOC) del paquete Opus.
    private static func opusSamples(_ packet: [UInt8], sampleRate: Double) -> Int {
        guard let toc = packet.first else { return Int(sampleRate * 0.02) }
        let config = Int(toc >> 3)
        let ms: Double
        if config < 12 { ms = [10, 20, 40, 60][config % 4] }
        else if config < 16 { ms = [10, 20][config % 2] }
        else { ms = [2.5, 5, 10, 20][config % 4] }
        var count = 1
        switch toc & 3 {
        case 1, 2: count = 2
        case 3: count = packet.count > 1 ? Int(packet[1] & 0x3F) : 1
        default: count = 1
        }
        return max(1, Int(sampleRate * ms / 1000) * count)
    }

    private static func decodePackets(_ packets: [[UInt8]], sampleRate: Double, channels: Int, framesPerPacket: Int,
                                      to output: URL, method: String) -> Result<Decoded, Error> {
        var asbd = AudioStreamBasicDescription()
        asbd.mSampleRate = sampleRate
        asbd.mFormatID = kAudioFormatOpus
        asbd.mChannelsPerFrame = UInt32(channels)
        asbd.mFramesPerPacket = UInt32(framesPerPacket)
        guard let opus = AVAudioFormat(streamDescription: &asbd),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: AVAudioChannelCount(channels), interleaved: false),
              let converter = AVAudioConverter(from: opus, to: pcm) else {
            return .failure(DecodeError(message: "iOS no acepta ese formato Opus"))
        }
        try? FileManager.default.removeItem(at: output)
        guard let file = try? AVAudioFile(forWriting: output, settings: pcm.settings, commonFormat: .pcmFormatFloat32, interleaved: false) else {
            return .failure(DecodeError(message: "no se pudo crear el archivo convertido"))
        }
        var good = 0, bad = 0
        var frames: AVAudioFramePosition = 0
        for packet in packets {
            let size = packet.count
            let compressed = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: size)
            packet.withUnsafeBytes { raw in compressed.data.copyMemory(from: raw.baseAddress!, byteCount: size) }
            compressed.byteLength = UInt32(size)
            compressed.packetCount = 1
            compressed.packetDescriptions?[0] = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(size))
            guard let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(max(5760, framesPerPacket))) else { bad += 1; continue }
            var given = false
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inputStatus in
                if given { inputStatus.pointee = .noDataNow; return nil }
                given = true
                inputStatus.pointee = .haveData
                return compressed
            }
            if status == .error || out.frameLength == 0 { bad += 1; continue }
            do { try file.write(from: out) } catch { bad += 1; continue }
            good += 1
            frames += AVAudioFramePosition(out.frameLength)
        }
        let total = good + bad
        guard total > 0, good * 10 >= total * 8, frames > Int64(sampleRate / 2) else {
            try? FileManager.default.removeItem(at: output)
            return .failure(DecodeError(message: "\(bad) de \(total) paquetes no se pudieron leer"))
        }
        return .success(Decoded(method: "\(method) (\(good) paquetes)", seconds: Double(frames) / sampleRate, playable: output))
    }
}
