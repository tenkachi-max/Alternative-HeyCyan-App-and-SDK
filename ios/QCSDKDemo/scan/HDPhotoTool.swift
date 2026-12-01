//
//  HDPhotoTool.swift
//  Herramienta foto_hd de la IA: saca una foto de 8 MP con los lentes, la baja por Wi-Fi (el mismo
//  flujo que el botón "Foto HD", sin pantalla), espera a que vuelva internet y se la entrega a la IA.
//

import Foundation
import UIKit

final class HDPhotoTool {
    static let shared = HDPhotoTool()
    private var importer: WiFiImporter?

    private func log(_ line: String) { GlassesHub.shared().logEvent("Foto HD (IA): " + line) }

    func capture(_ completion: @escaping (Data?, String) -> Void) {
        guard importer == nil else { completion(nil, "Ya se está sacando una foto en alta calidad; espera a que termine."); return }
        guard GlassesHub.shared().state == .connected else { completion(nil, "Los lentes no están conectados por Bluetooth."); return }
        let importer = WiFiImporter()
        self.importer = importer
        let started = Date()
        log("pedida")
        importer.start(onlyLatestPhoto: true)
        poll(importer, started: started, completion: completion)
    }

    private func poll(_ importer: WiFiImporter, started: Date, completion: @escaping (Data?, String) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self = self else { return }
            let elapsed = Date().timeIntervalSince(started)
            switch importer.phase {
            case .hdReady:
                guard let data = importer.hdData else {
                    self.importer = nil
                    completion(nil, "No se encontró la foto nueva en los lentes.")
                    return
                }
                let prepared = ImageTools.preparedForAPI(data)
                let size = UIImage(data: prepared).map { "\(Int($0.size.width * $0.scale))×\(Int($0.size.height * $0.scale))" } ?? "?"
                // La red de los lentes ya se apagó: esperar internet para que la IA pueda responder.
                WiFiImporter.waitForInternet { ok in
                    self.importer = nil
                    self.log(String(format: "lista en %.0f s (%@, %d KB)%@", Date().timeIntervalSince(started), size,
                                    prepared.count / 1024, ok ? "" : "; internet tardó en volver"))
                    completion(prepared, "Foto en alta calidad (\(size)) tomada con los lentes recién. Responde mirándola.")
                }
            case .failed(let message):
                self.importer = nil
                self.log("falló: \(message)")
                completion(nil, "No se pudo sacar la foto en alta calidad: \(message) Díselo en una frase.")
            default:
                if elapsed > 85 {
                    importer.cancel()
                    self.importer = nil
                    let background = UIApplication.shared.applicationState != .active
                    self.log("tardó demasiado\(background ? " (app en segundo plano)" : "")")
                    completion(nil, background
                               ? "No se pudo conectar al Wi-Fi de los lentes con la app cerrada. Dile que abra la app y lo pida de nuevo."
                               : "La foto en alta calidad tardó demasiado (no se pudo conectar al Wi-Fi de los lentes). Díselo en una frase.")
                } else {
                    self.poll(importer, started: started, completion: completion)
                }
            }
        }
    }
}
