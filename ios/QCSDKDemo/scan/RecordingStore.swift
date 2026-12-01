//
//  RecordingStore.swift
//  Grabaciones de audio de los lentes (mantener presionado el botón superior).
//  Se bajan por Wi-Fi junto con las fotos y se guardan en Documents/Grabaciones.
//  Primera etapa: guardar y anotar en el registro el formato del archivo, para saber cómo
//  reproducirlo y transcribirlo (los lentes las guardan como .opus).
//

import Foundation
import AVFoundation

final class RecordingStore {
    static let shared = RecordingStore()

    static let audioExtensions: Set<String> = ["opus", "ogg", "wav", "mp3", "m4a", "aac", "amr", "pcm", "caf"]

    let directory: URL
    private let fm = FileManager.default

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directory = docs.appendingPathComponent("Grabaciones", isDirectory: true)
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func isAudio(_ filename: String) -> Bool {
        audioExtensions.contains((filename as NSString).pathExtension.lowercased())
    }

    var files: [URL] {
        let list = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return list.filter { RecordingStore.isAudio($0.lastPathComponent) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func contains(_ filename: String) -> Bool { fm.fileExists(atPath: directory.appendingPathComponent(filename).path) }

    /// Guarda una grabación descargada y anota en el registro cómo viene (para diagnosticar el formato).
    @discardableResult
    func add(downloadedFile temp: URL, named filename: String) -> URL? {
        let destination = directory.appendingPathComponent(filename)
        try? fm.removeItem(at: destination)
        do { try fm.moveItem(at: temp, to: destination) } catch {
            do { try fm.copyItem(at: temp, to: destination) } catch { return nil }
        }
        describe(destination)
        return destination
    }

    /// Tamaño, primeros bytes y si iOS lo puede abrir como audio.
    func describe(_ url: URL) {
        let data = (try? Data(contentsOf: url)) ?? Data()
        let head = data.prefix(48).map { String(format: "%02x", $0) }.joined(separator: " ")
        var line = "Grabación \(url.lastPathComponent): \(data.count / 1024) KB · inicio: \(head)"
        if let file = try? AVAudioFile(forReading: url) {
            let seconds = Double(file.length) / file.fileFormat.sampleRate
            line += String(format: " · iOS la abre: %.0f s, %.0f Hz, %d canal(es)", seconds, file.fileFormat.sampleRate,
                           Int(file.fileFormat.channelCount))
        } else {
            line += " · iOS no la abre directamente (formato propio de los lentes)"
        }
        GlassesHub.shared().logEvent(line)
    }
}
