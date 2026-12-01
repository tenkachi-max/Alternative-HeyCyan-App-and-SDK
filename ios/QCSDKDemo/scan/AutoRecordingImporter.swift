//
//  AutoRecordingImporter.swift
//  Baja sola una grabación nueva de los lentes (cuando sube el contador de audios), sin entrar a
//  Galería → Importar. Usa el mismo WiFiImporter: el iPhone se conecta unos segundos al Wi-Fi de
//  los lentes y vuelve.
//
//  No interrumpe al asistente: si está escuchando o respondiendo (necesita internet), espera.
//  Con la app en segundo plano iOS puede no dejar conectarse al Wi-Fi: queda pendiente y se baja
//  apenas se abra la app.
//

import Foundation
import UIKit

final class AutoRecordingImporter {
    static let shared = AutoRecordingImporter()
    private static let enabledKey = "LentesGrabacionesAutomaticas"

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    private var observers: [NSObjectProtocol] = []
    private var pending = false
    private var importer: WiFiImporter?
    private var startedAt: Date?

    private func log(_ line: String) { GlassesHub.shared().logEvent("Grabaciones: " + line) }

    func setUp() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: Notification.Name("GlassesHubNewRecordingNotification"), object: nil, queue: .main) { [weak self] _ in
            guard AutoRecordingImporter.enabled else { return }
            self?.log("grabación nueva en los lentes: se baja sola")
            self?.pending = true
            // Unos segundos para que los lentes terminen de guardar el archivo.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self?.tryStart() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.tryStart()
        })
    }

    private func tryStart(attempt: Int = 0) {
        guard pending, AutoRecordingImporter.enabled else { return }
        if let started = startedAt, Date().timeIntervalSince(started) < 300 { return }   // ya está bajando
        guard GlassesHub.shared().state == .connected else { return }
        if UIApplication.shared.applicationState != .active {
            if attempt == 0 { log("la app está en segundo plano: se baja al abrirla") }
            return
        }
        if ClaudeBridge.shared().busy || GlassesHub.shared().photoInTransit {
            // El asistente necesita internet (o viene una foto): esperar.
            if attempt < 30 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.tryStart(attempt: attempt + 1) }
            }
            return
        }
        pending = false
        startedAt = Date()
        let importer = WiFiImporter()
        self.importer = importer
        importer.start(onlyLatestPhoto: false)
        watch(importer, checks: 0)
    }

    /// Revisa cada 2 s cómo va; al terminar libera el importador.
    private func watch(_ importer: WiFiImporter, checks: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self = self else { return }
            switch importer.phase {
            case .finished(let n):
                self.log("descarga automática lista (\(n) archivos nuevos)")
                self.done()
            case .failed(let message):
                self.log("la descarga automática falló: \(message)")
                self.done()
            default:
                if checks > 150 {  // ~5 min
                    self.log("la descarga automática tardó demasiado: se cancela")
                    importer.cancel()
                    self.done()
                } else {
                    self.watch(importer, checks: checks + 1)
                }
            }
        }
    }

    private func done() {
        importer = nil
        startedAt = nil
    }
}
