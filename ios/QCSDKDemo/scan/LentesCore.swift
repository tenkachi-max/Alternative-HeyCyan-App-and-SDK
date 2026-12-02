//
//  LentesCore.swift
//  Tema visual y modelos observables que conectan SwiftUI con los servicios
//  en Objective-C (GlassesHub para los lentes y ClaudeBridge para la IA).
//

import SwiftUI
import UIKit

// MARK: - Tema

enum Theme {
    static let background = Color.black
    static let card = Color(red: 0.11, green: 0.11, blue: 0.12)
    static let cardHigh = Color(red: 0.16, green: 0.16, blue: 0.18)
    static let border = Color.white.opacity(0.08)
    static let accent = Color(red: 0.10, green: 0.76, blue: 0.96)
    static let textSecondary = Color.white.opacity(0.6)
    static let aiGradient = LinearGradient(
        colors: [Color(red: 0.31, green: 0.45, blue: 1.0), Color(red: 0.62, green: 0.35, blue: 0.98), Color(red: 0.10, green: 0.76, blue: 0.96)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// Tarjeta de vidrio (Liquid Glass en iOS 26; antes, material translúcido sobre gris oscuro).
struct CardModifier: ViewModifier {
    var padding: CGFloat = 16
    var interactive = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        content
            .padding(padding)
            .clipShape(shape)
            .contentShape(shape)
            .lentesGlass(shape, interactive: interactive, base: Theme.card.opacity(0.55))
    }
}

extension View {
    func card(padding: CGFloat = 16, interactive: Bool = false) -> some View {
        modifier(CardModifier(padding: padding, interactive: interactive))
    }

    /// Estilo común de las pantallas que se abren encima (hojas): una sola columna a lo ancho (en
    /// los iPhone grandes se veía una columna angosta con bordes grises), fondo oscuro y el celeste
    /// de la app en botones y enlaces (antes algunos salían en azul del sistema).
    func lentesSheet() -> some View {
        self.navigationViewStyle(.stack)
            .preferredColorScheme(.dark)
            .accentColor(Theme.accent)
    }
}

struct PillButtonStyle: ButtonStyle {
    var filled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Capsule())
            .lentesGlass(Capsule(), interactive: true, tint: filled ? Theme.accent.opacity(0.85) : nil, base: Theme.cardHigh.opacity(0.6))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Notificaciones de los servicios Objective-C

enum LentesNotification {
    static let glassesChanged = Notification.Name("GlassesHubDidChangeNotification")
    static let claudeStatus = Notification.Name("ClaudeBridgeStatusNotification")
    static let claudeEntries = Notification.Name("ClaudeBridgeEntriesNotification")
    static let galleryChanged = Notification.Name("LentesGalleryChangedNotification")
}

// MARK: - Lentes

final class GlassesModel: ObservableObject {
    static let shared = GlassesModel()

    @Published var state: QCState = .unkown
    @Published var battery: Int = -1
    @Published var charging = false
    @Published var name = "Lentes"
    @Published var photoCount = 0
    @Published var videoCount = 0
    @Published var audioCount = 0
    @Published var recordingVideo = false
    @Published var eventLog: [String] = []

    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: LentesNotification.glassesChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    var hub: GlassesHub { GlassesHub.shared() }
    var connected: Bool { state == .connected }

    /// Estado sin la batería (en Inicio la batería va en su propia etiqueta).
    var connectionText: String {
        switch state {
        case .connected: return "Conectados"
        case .connecting: return "Conectando…"
        case .unbind: return "Sin lentes vinculados"
        default: return "Desconectados"
        }
    }

    var statusText: String {
        switch state {
        case .connected:
            var text = "Conectados"
            if battery >= 0 { text += " · \(battery)%" + (charging ? " cargando" : "") }
            return text
        case .connecting: return "Conectando…"
        case .unbind: return "Sin lentes vinculados"
        default: return "Desconectados"
        }
    }

    func refresh() {
        let hub = self.hub
        state = hub.state
        battery = hub.battery
        charging = hub.charging
        if let n = hub.deviceName, !n.isEmpty { name = n }
        photoCount = hub.photoCount
        videoCount = hub.videoCount
        audioCount = hub.audioCount
        recordingVideo = hub.recordingVideo
        eventLog = hub.eventLog
    }

    func claim() { hub.claimDelegates(); refresh() }
}

// MARK: - Asistente

struct ChatEntry: Identifiable, Equatable {
    let id: String
    let date: Date
    let question: String
    let answer: String
    let actions: String
    let imageFile: String?
    let resolution: String?
    let raw: [AnyHashable: Any]

    static func == (a: ChatEntry, b: ChatEntry) -> Bool { a.id == b.id }

    var image: UIImage? { ClaudeBridge.shared().image(forEntry: raw) }
}

final class AssistantModel: ObservableObject {
    static let shared = AssistantModel()

    @Published var status = ""
    @Published var entries: [ChatEntry] = []   // más antiguo primero (orden de chat)
    @Published var busy = false

    private var observers: [NSObjectProtocol] = []

    private init() {
        observers.append(NotificationCenter.default.addObserver(forName: LentesNotification.claudeStatus, object: nil, queue: .main) { [weak self] note in
            self?.status = (note.userInfo?["status"] as? String) ?? ""
            self?.busy = ClaudeBridge.shared().busy
        })
        observers.append(NotificationCenter.default.addObserver(forName: LentesNotification.claudeEntries, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        })
        reload()
        status = ClaudeBridge.shared().lastStatus
    }

    var bridge: ClaudeBridge { ClaudeBridge.shared() }
    var hasApiKey: Bool { ClaudeBridge.apiKey() != nil }

    func reload() {
        let raw = bridge.entries
        var list: [ChatEntry] = []
        for (i, e) in raw.enumerated() {
            let date = (e["fecha"] as? Date) ?? Date()
            let image = e["imagen"] as? String
            // Id estable: si cambiara al llegar una respuesta nueva, el chat redibujaría todo.
            let id = (e["id"] as? String) ?? image ?? "\(date.timeIntervalSince1970)-\(raw.count - i)"
            list.append(ChatEntry(id: id, date: date,
                                  question: (e["pregunta"] as? String) ?? "",
                                  answer: (e["respuesta"] as? String) ?? "",
                                  actions: (e["acciones"] as? String) ?? "",
                                  imageFile: image,
                                  resolution: e["resolucion"] as? String,
                                  raw: e))
        }
        entries = list.reversed()
        busy = bridge.busy
    }

    func ask(_ text: String, image: Data? = nil, speak: Bool = false) {
        bridge.ask(text: text, image: image, speak: speak)
    }
}

// MARK: - Utilidades

enum ImageTools {
    /// Reduce una foto a un tamaño adecuado para la API (lado mayor 1568 px) y la comprime en JPEG.
    static func preparedForAPI(_ data: Data, maxSide: CGFloat = 1568) -> Data {
        guard let image = UIImage(data: data) else { return data }
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        if scale >= 1, data.count < 3_500_000 { return data }
        let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.85) ?? data
    }

    static func thumbnail(_ image: UIImage, maxSide: CGFloat = 400) -> UIImage {
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

let relativeDateFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "es_CL")
    f.dateFormat = "d MMM, HH:mm"
    return f
}()

func friendlyDate(_ date: Date) -> String {
    if Calendar.current.isDateInToday(date) {
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return "Hoy, " + f.string(from: date)
    }
    if Calendar.current.isDateInYesterday(date) {
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        return "Ayer, " + f.string(from: date)
    }
    return relativeDateFormatter.string(from: date)
}
