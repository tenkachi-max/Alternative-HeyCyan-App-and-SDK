//
//  DevicesView.swift
//  Pestaña Dispositivos: los lentes, su estado y accesos rápidos.
//

import SwiftUI
import MapKit

struct DevicesView: View {
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var glasses: GlassesModel
    @EnvironmentObject var assistant: AssistantModel
    @EnvironmentObject var gallery: GalleryStore
    @EnvironmentObject var expiry: ExpiryReminder

    @StateObject private var lastSeen = LastSeenModel()
    @State private var showScan = false
    @State private var appeared = false
    @State private var glow = false

    var body: some View {
        NavigationView {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    if expiry.shouldWarn { ExpiryBanner() }
                    hero.riseIn()
                    if !glasses.connected, let seen = lastSeen.place { lastSeenCard(seen) }
                    if !assistant.status.isEmpty { statusCapsule }
                    quickActions.riseIn(delay: 0.08)
                    capture.riseIn(delay: 0.16)
                    recentMedia.riseIn(delay: 0.24)
                    Spacer(minLength: 90)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .animation(.spring(response: 0.5, dampingFraction: 0.86), value: assistant.status.isEmpty)
                .animation(.easeInOut(duration: 0.3), value: assistant.status)
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: assistant.busy)
            }
            .background(AmbientBackground())
            .navigationTitle("Dispositivos")
            .navigationBarTitleDisplayMode(.large)
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showScan, onDismiss: { glasses.claim() }) {
            ScanScreen().ignoresSafeArea()
        }
        .onChange(of: glasses.state) { newState in
            if newState == .connected && showScan { showScan = false }
        }
        .onAppear {
            glasses.claim()
            withAnimation(.spring(response: 0.6, dampingFraction: 0.8)) { appeared = true }
            withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { glow = true }
        }
    }

    // MARK: Lentes

    private var hero: some View {
        VStack(spacing: 16) {
            ZStack {
                // Luz que respira detrás de los lentes: arcoíris si están conectados.
                Circle()
                    .fill(Color.white.opacity(0.05))
                    .frame(width: 210, height: 210)
                    .blur(radius: 40)
                    .scaleEffect(glow ? 1.08 : 0.92)
                    .opacity(glasses.connected ? 0 : 1)
                LivingGradient()
                    .clipShape(Circle())
                    .frame(width: 190, height: 190)
                    .blur(radius: 45)
                    .scaleEffect(glow ? 1.1 : 0.9)
                    .opacity(glasses.connected ? 0.45 : 0)
                    .animation(.easeInOut(duration: 0.8), value: glasses.connected)
                Image(systemName: "eyeglasses")
                    .font(.system(size: 120, weight: .thin))
                    .foregroundColor(glasses.connected ? .white : Color.white.opacity(0.45))
                    .scaleEffect(appeared ? 1 : 0.8)
                    .opacity(appeared ? 1 : 0)
            }
            .frame(height: 170)

            VStack(spacing: 6) {
                Text(glasses.name).font(.system(size: 24, weight: .bold))
                HStack(spacing: 8) {
                    if glasses.connected { PulsingDot(color: .green) }
                    Text(glasses.connectionText).foregroundColor(Theme.textSecondary).font(.system(size: 15))
                    if glasses.battery >= 0 { BatteryPill(level: glasses.battery, charging: glasses.charging) }
                }
            }

            if glasses.state != .connected {
                Button(glasses.state == .connecting ? "Conectando…" : "Agregar dispositivo") { showScan = true }
                    .buttonStyle(PillButtonStyle())
                    .disabled(glasses.state == .connecting)
            }
        }
        .frame(maxWidth: .infinity)
        .card(padding: 20)
    }

    // MARK: ¿Dónde dejé mis lentes?

    private func lastSeenCard(_ seen: LastSeenModel.Place) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "¿Dónde dejé mis lentes?")
            VStack(alignment: .leading, spacing: 10) {
                Map(coordinateRegion: .constant(MKCoordinateRegion(center: seen.coordinate,
                                                                   latitudinalMeters: 350, longitudinalMeters: 350)),
                    interactionModes: [],
                    annotationItems: [seen]) { place in
                    MapMarker(coordinate: place.coordinate, tint: .cyan)
                }
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .allowsHitTesting(false)

                Text("Se desconectaron \(seen.whenText)").font(.system(size: 16, weight: .semibold))
                if let address = seen.address {
                    Text("Cerca de \(address)").font(.system(size: 14)).foregroundColor(Theme.textSecondary)
                }
                Text(seen.precisionText).font(.system(size: 13)).foregroundColor(Theme.textSecondary)

                Button {
                    let url = URL(string: "https://maps.apple.com/?daddr=\(seen.coordinate.latitude),\(seen.coordinate.longitude)&dirflg=w")!
                    UIApplication.shared.open(url)
                } label: { Label("Cómo llegar", systemImage: "figure.walk") }
                .buttonStyle(PillButtonStyle())

                if !lastSeen.hasAlways {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Text("Para que funcione también con la app cerrada, permite la ubicación \"Siempre\" (toca aquí → Ubicación → Siempre).")
                            .font(.system(size: 13)).foregroundColor(.orange).multilineTextAlignment(.leading)
                    }
                }
            }
            .card(padding: 14)
        }
    }

    /// Rectángulo con lo que está haciendo la IA. Aparece y se va con una animación (antes saltaba
    /// de golpe y empujaba la pantalla): crece desde arriba mientras lo de abajo baja suave, y el
    /// texto cambia con un fundido.
    private var statusCapsule: some View {
        HStack(spacing: 12) {
            AIOrb(active: assistant.busy, size: 34)
            Text(assistant.status)
                .font(.system(size: 15, weight: .medium))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id(assistant.status)
                .transition(.opacity)
            if assistant.busy {
                Button { ClaudeBridge.shared().stop() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 14, weight: .semibold)).glassCircle(size: 36)
                }
                .buttonStyle(ScaleButtonStyle())
                .transition(.scale.combined(with: .opacity))
            }
        }
        .card(padding: 12)
        .transition(.asymmetric(insertion: .scale(scale: 0.9, anchor: .top).combined(with: .opacity),
                                removal: .scale(scale: 0.95, anchor: .top).combined(with: .opacity)))
    }

    // MARK: Accesos rápidos

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Asistente")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ActionTile(icon: "mic.fill", title: "Preguntar", subtitle: "Solo con la voz", gradient: true) {
                    ClaudeBridge.shared().askByVoice()
                }
                ActionTile(icon: "camera.viewfinder", title: "Mirar y preguntar", subtitle: "Foto rápida", gradient: true) {
                    guard glasses.connected else { showScan = true; return }
                    glasses.hub.takeAIPhoto()
                }
                ActionTile(icon: "camera.aperture", title: "Foto HD", subtitle: "Máxima nitidez") {
                    guard glasses.connected else { showScan = true; return }
                    router.importerOnlyLatestForHD = true
                    router.showImporter = true
                }
                ActionTile(icon: "character.bubble.fill", title: "Traducir", subtitle: "En vivo") {
                    router.showTranslator = true
                }
            }
        }
    }

    private var capture: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Capturar")
            HStack(spacing: 12) {
                CaptureButton(icon: "camera.fill", title: "Foto", active: false) {
                    guard glasses.connected else { showScan = true; return }
                    glasses.hub.takePhoto()
                }
                CaptureButton(icon: glasses.recordingVideo ? "stop.fill" : "video.fill",
                              title: glasses.recordingVideo ? "Detener" : "Video", active: glasses.recordingVideo) {
                    guard glasses.connected else { showScan = true; return }
                    if glasses.recordingVideo { glasses.hub.stopVideo() } else { glasses.hub.startVideo() }
                }
                CaptureButton(icon: "square.and.arrow.down.fill", title: "Importar", active: false) {
                    router.importerOnlyLatestForHD = false
                    router.showImporter = true
                }
            }
            if glasses.connected {
                Text("En los lentes: \(glasses.photoCount) fotos · \(glasses.videoCount) videos")
                    .font(.system(size: 13)).foregroundColor(Theme.textSecondary)
            }
        }
    }

    private var recentMedia: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Recientes", action: gallery.items.isEmpty ? nil : "Ver todo") {
                withAnimation(.spring()) { router.tab = .gallery }
            }
            if gallery.items.isEmpty && assistant.entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 34)).foregroundColor(Theme.textSecondary)
                    Text("Tus fotos y videos aparecerán aquí").foregroundColor(Theme.textSecondary).font(.system(size: 15))
                }
                .frame(maxWidth: .infinity, minHeight: 140)
                .card()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(gallery.items.prefix(12)) { item in
                            GalleryThumb(item: item).frame(width: 110, height: 140)
                                .onTapGesture { withAnimation(.spring()) { router.tab = .gallery } }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Componentes

struct BatteryPill: View {
    let level: Int
    let charging: Bool
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: charging ? "battery.100.bolt" : (level > 60 ? "battery.75" : level > 25 ? "battery.50" : "battery.25"))
            Text("\(level)%")
        }
        .font(.system(size: 12, weight: .semibold))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Theme.cardHigh).clipShape(Capsule())
        .foregroundColor(level <= 20 && !charging ? .red : .white)
    }
}

struct ActionTile: View {
    let icon: String
    let title: String
    let subtitle: String
    var gradient = false
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            action()
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    if gradient {
                        LivingCircle(size: 42)
                    } else {
                        Circle().fill(Theme.cardHigh).frame(width: 42, height: 42)
                    }
                    Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                        .lineLimit(1)
                    Text(subtitle).font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                        .id(subtitle)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 14, interactive: true)
            .animation(.easeInOut(duration: 0.25), value: subtitle)
            .animation(.easeInOut(duration: 0.25), value: title)
        }
        .buttonStyle(ScaleButtonStyle())
    }
}

/// Permite alternar entre degradado y color plano sin AnyShapeStyle (iOS 15).
enum AnyShapeStyleBox {
    static var gradient: LinearGradient { Theme.aiGradient }
    static var plain: LinearGradient { LinearGradient(colors: [Theme.cardHigh, Theme.cardHigh], startPoint: .top, endPoint: .bottom) }
}

struct ScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct CaptureButton: View {
    let icon: String
    let title: String
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            action()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 20, weight: .semibold))
                    .foregroundColor(active ? .red : .white)
                Text(title).font(.system(size: 13, weight: .medium)).foregroundColor(.white)
            }
            .frame(maxWidth: .infinity, minHeight: 78)
            .card(padding: 8, interactive: true)
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(active ? Color.red.opacity(0.7) : .clear, lineWidth: 2))
        }
        .buttonStyle(ScaleButtonStyle())
    }
}

// MARK: - Último lugar de los lentes

final class LastSeenModel: ObservableObject {
    struct Place: Identifiable {
        let id = UUID()
        let coordinate: CLLocationCoordinate2D
        let precision: Double
        let date: Date
        let address: String?
        let oldMinutes: Int
        var whenText: String { GlassesLocator.shared().whenText(date) }
        var precisionText: String {
            var text = "Precisión: unos \(Int(precision)) metros"
            if oldMinutes > 2 { text += " · ubicación de \(oldMinutes) min antes" }
            return text
        }
    }

    @Published var place: Place?
    @Published var hasAlways = false
    private var observers: [NSObjectProtocol] = []

    init() {
        reload()
        observers.append(NotificationCenter.default.addObserver(forName: NSNotification.Name.GlassesLocatorChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        })
        // Al volver a la app se actualiza el "hace X min" y el permiso.
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        })
    }

    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    func reload() {
        let locator = GlassesLocator.shared()
        hasAlways = locator.hasAlwaysPermission
        guard let seen = locator.lastSeen,
              let lat = seen["lat"] as? Double, let lon = seen["lon"] as? Double,
              let date = seen["fecha"] as? Date else { place = nil; return }
        place = Place(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                      precision: seen["precision"] as? Double ?? 0,
                      date: date,
                      address: seen["direccion"] as? String,
                      oldMinutes: Int((seen["edad"] as? Double ?? 0) / 60))
    }
}
