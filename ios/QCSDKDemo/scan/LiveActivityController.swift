//
//  LiveActivityController.swift
//  Muestra el estado del asistente en la pantalla bloqueada y en la Dynamic Island
//  ("Escuchando…", "Pensando…", la última respuesta). La extensión LentesWidget dibuja la vista.
//
//  iOS solo deja EMPEZAR una actividad con la app en pantalla: se empieza al abrir la app (con
//  los lentes conectados) y después se actualiza también en segundo plano. iOS la cierra sola a
//  las 8 horas; se vuelve a crear la próxima vez que se abra la app.
//

import Foundation
import UIKit
import ActivityKit

@objc final class LiveActivityController: NSObject {
    @objc static let shared = LiveActivityController()

    private static let enabledKey = "LentesLiveActivity"
    private var observers: [NSObjectProtocol] = []
    private var scheduled = false
    private var lastKey = ""

    /// Mostrar el estado en la pantalla bloqueada (por defecto sí).
    @objc static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            shared.refresh()
        }
    }

    /// iOS 16.2 o más nuevo (donde existe la actividad en vivo).
    @objc static var supported: Bool {
        if #available(iOS 16.2, *) { return true }
        return false
    }

    @objc func setUp() {
        guard observers.isEmpty else { return }
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            Notification.Name("ClaudeBridgeStatusNotification"),
            Notification.Name("GlassesHubDidChangeNotification"),
            UIApplication.didBecomeActiveNotification,
        ]
        for name in names {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        refresh()
    }

    /// Agrupa los cambios seguidos en una sola actualización.
    func refresh() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self = self else { return }
            self.scheduled = false
            if #available(iOS 16.2, *) { self.apply() }
        }
    }

    private func log(_ line: String) { GlassesHub.shared().logEvent("Pantalla bloqueada: " + line) }

    // MARK: Estado

    private func clip(_ text: String, _ max: Int) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return t.count > max ? String(t.prefix(max - 1)) + "…" : t
    }

    @available(iOS 16.2, *)
    private func currentState() -> LentesActivityAttributes.ContentState {
        let hub = GlassesHub.shared()
        let bridge = ClaudeBridge.shared()
        let battery = hub.battery
        guard hub.state == .connected else {
            return .init(phase: "disconnected", status: "Lentes desconectados", detail: "", battery: -1)
        }
        let status = bridge.lastStatus
        let lower = status.lowercased()
        var phase = "idle"
        if bridge.busy {
            if lower.contains("escuch") || status == "…" { phase = "listening" }
            else if lower.contains("foto") { phase = "photo" }
            else if lower.contains("hablando") { phase = "speaking" }
            else { phase = "thinking" }
        }
        let last = bridge.entries.first
        let lastAnswer = (last?["respuesta"] as? String) ?? ""
        let lastQuestion = (last?["pregunta"] as? String) ?? ""
        switch phase {
        case "listening":
            return .init(phase: phase, status: status == "…" ? "Te escucho…" : clip(status, 40), detail: "", battery: battery)
        case "photo":
            return .init(phase: phase, status: clip(status, 40), detail: "", battery: battery)
        case "thinking":
            return .init(phase: phase, status: clip(status.isEmpty ? "Pensando…" : status, 40), detail: "", battery: battery)
        case "speaking":
            return .init(phase: phase, status: "Respondiendo", detail: clip(lastAnswer, 160), battery: battery)
        default:
            if lastAnswer.isEmpty {
                return .init(phase: "idle", status: "Listo", detail: "Aprieta el botón de voz de los lentes para preguntar.", battery: battery)
            }
            return .init(phase: "idle", status: clip(lastQuestion.isEmpty ? "Listo" : lastQuestion, 40),
                         detail: clip(lastAnswer, 160), battery: battery)
        }
    }

    @available(iOS 16.2, *)
    private func apply() {
        let activities = Activity<LentesActivityAttributes>.activities
        let connected = GlassesHub.shared().state == .connected
        guard LiveActivityController.enabled, ActivityAuthorizationInfo().areActivitiesEnabled, connected else {
            if !activities.isEmpty {
                let final = currentState()
                for activity in activities {
                    Task { await activity.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: .immediate) }
                }
                lastKey = ""
                log(connected ? "se quitó" : "se quitó (lentes desconectados)")
            }
            return
        }
        let state = currentState()
        let key = "\(state.phase)|\(state.status)|\(state.detail)|\(state.battery)"
        if let activity = activities.first {
            guard key != lastKey else { return }
            lastKey = key
            Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
            return
        }
        // Empezar solo se puede con la app en pantalla.
        guard UIApplication.shared.applicationState == .active else { return }
        do {
            _ = try Activity.request(attributes: LentesActivityAttributes(name: "Lentes IA"),
                                     content: ActivityContent(state: state, staleDate: nil), pushType: nil)
            lastKey = key
            log("activada")
        } catch {
            log("no se pudo activar (\(error.localizedDescription))")
        }
    }
}
