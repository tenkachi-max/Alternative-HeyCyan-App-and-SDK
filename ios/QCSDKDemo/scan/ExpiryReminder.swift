//
//  ExpiryReminder.swift
//  La app está firmada con una cuenta gratuita de Apple y deja de abrir a los 7 días.
//  Aquí se lee la fecha real de vencimiento del perfil que instala Sideloadly,
//  se muestra un aviso en la app y se programan notificaciones para reinstalar a tiempo.
//

import SwiftUI
import UserNotifications

final class ExpiryReminder: ObservableObject {
    static let shared = ExpiryReminder()

    @Published var expiration: Date?
    @Published var installed: Date?
    @Published var fromProfile = false
    @Published var notificationsEnabled: Bool = (UserDefaults.standard.object(forKey: "vencimiento.notificaciones") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "vencimiento.notificaciones") }
    }

    private init() { refresh() }

    var remaining: TimeInterval? { expiration.map { $0.timeIntervalSinceNow } }
    var shouldWarn: Bool { (remaining ?? .infinity) < 2 * 24 * 3600 }

    var remainingText: String {
        guard let r = remaining else { return fromProfile ? "Fecha desconocida" : "No vence (TestFlight)" }
        if r <= 0 { return "Vencida" }
        let days = Int(r / 86400), hours = Int(r.truncatingRemainder(dividingBy: 86400) / 3600)
        if days >= 1 { return "Quedan \(days) \(days == 1 ? "día" : "días") y \(hours) h" }
        return "Quedan \(hours) h"
    }

    var expirationText: String {
        guard let e = expiration else { return "—" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_CL")
        f.dateFormat = "EEEE d 'de' MMMM, HH:mm"
        return f.string(from: e).capitalized
    }

    func refresh() {
        if let profile = ExpiryReminder.readProvisioningProfile() {
            expiration = profile.expiration
            installed = profile.created
            fromProfile = true
        } else {
            // Sin perfil = instalada desde TestFlight (Apple firma la app y no deja perfil). No
            // vence en 7 días: antes se estimaba igual y salía "Vencida" sin motivo.
            let attrs = try? FileManager.default.attributesOfItem(atPath: Bundle.main.bundlePath)
            installed = attrs?[.creationDate] as? Date
            expiration = nil
            fromProfile = false
        }
        scheduleNotifications()
    }

    private static func readProvisioningProfile() -> (created: Date?, expiration: Date)? {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let data = FileManager.default.contents(atPath: path),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)) else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let expiration = plist["ExpirationDate"] as? Date else { return nil }
        return (plist["CreationDate"] as? Date, expiration)
    }

    func scheduleNotifications() {
        let center = UNUserNotificationCenter.current()
        let ids = ["vencimiento.1dia", "vencimiento.3horas"]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        guard notificationsEnabled, let expiration = expiration else { return }

        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else { return }
            let plan: [(String, TimeInterval, String)] = [
                (ids[0], 24 * 3600, "Mañana vence la app de tus lentes"),
                (ids[1], 3 * 3600, "La app de tus lentes vence en 3 horas"),
            ]
            for (id, before, title) in plan {
                let fire = expiration.addingTimeInterval(-before)
                guard fire > Date() else { continue }
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = "Conecta el iPhone al PC y reinstala el último .ipa con Sideloadly para que siga funcionando."
                content.sound = .default
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
    }
}

struct ExpiryBanner: View {
    @EnvironmentObject var expiry: ExpiryReminder
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.badge.exclamationmark.fill").font(.system(size: 22)).foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Hay que reinstalar pronto").font(.system(size: 15, weight: .semibold))
                Text("\(expiry.remainingText). Reinstala el .ipa con Sideloadly.")
                    .font(.system(size: 13)).foregroundColor(Theme.textSecondary)
            }
            Spacer()
        }
        .card(padding: 14)
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.orange.opacity(0.5), lineWidth: 1))
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
