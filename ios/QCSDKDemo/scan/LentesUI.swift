//
//  LentesUI.swift
//  Punto de entrada de la interfaz SwiftUI y menú inferior flotante animado.
//

import SwiftUI
import UIKit

/// Lo llama SceneDelegate (Objective-C) para crear la pantalla principal.
@objc final class LentesUI: NSObject {
    @objc static func makeRootViewController() -> UIViewController {
        LiveActivityController.shared.setUp()
        ClaudeTools.shared().recordingSearch = { query in RecordingStore.shared.searchForAssistant(query) }
        _ = RecordingStore.shared   // procesa grabaciones pendientes
        AutoRecordingImporter.shared.setUp()
        ClaudeTools.shared().hdPhotoCapture = { completion in HDPhotoTool.shared.capture { data, message in completion(data, message) } }
        let host = UIHostingController(rootView: RootView())
        host.view.backgroundColor = .black
        host.overrideUserInterfaceStyle = .dark
        // El celeste de la app también en lo que se abre encima (hojas, alertas, pantallas antiguas).
        host.view.tintColor = UIColor(Theme.accent)
        DispatchQueue.main.async { host.view.window?.tintColor = UIColor(Theme.accent) }
        return host
    }
}

enum AppTab: Int, CaseIterable, Identifiable {
    case devices, gallery, assistant, settings
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .devices: return "Dispositivos"
        case .gallery: return "Galería"
        case .assistant: return "IA"
        case .settings: return "Ajustes"
        }
    }

    var icon: String {
        switch self {
        case .devices: return "eyeglasses"
        case .gallery: return "photo.on.rectangle.angled"
        case .assistant: return "sparkles"
        case .settings: return "gearshape"
        }
    }

    var iconSelected: String {
        switch self {
        case .devices: return "eyeglasses"
        case .gallery: return "photo.fill.on.rectangle.fill"
        case .assistant: return "sparkles"
        case .settings: return "gearshape.fill"
        }
    }
}

final class AppRouter: ObservableObject {
    static let shared = AppRouter()
    @Published var tab: AppTab = .devices
    @Published var showTranslator = false
    @Published var showImporter = false
    @Published var importerOnlyLatestForHD = false
}

struct RootView: View {
    @StateObject private var router = AppRouter.shared
    @StateObject private var glasses = GlassesModel.shared
    @StateObject private var assistant = AssistantModel.shared
    @StateObject private var gallery = GalleryStore.shared
    @StateObject private var expiry = ExpiryReminder.shared
    @Namespace private var tabNamespace

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.background.ignoresSafeArea()

            // Todas las pestañas quedan vivas (conservan su estado) y se cruzan con un fundido.
            ZStack {
                tabContent(.devices) { DevicesView() }
                tabContent(.gallery) { GalleryView() }
                tabContent(.assistant) { ChatView() }
                tabContent(.settings) { SettingsView() }
            }

            if router.tab != .assistant {
                floatingTabBar
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .environmentObject(router)
        .environmentObject(glasses)
        .environmentObject(assistant)
        .environmentObject(gallery)
        .environmentObject(expiry)
        .preferredColorScheme(.dark)
        .accentColor(Theme.accent)
        .fullScreenCover(isPresented: $router.showTranslator) {
            TranslateView()
                .environmentObject(router).environmentObject(glasses).environmentObject(assistant)
        }
        .sheet(isPresented: $router.showImporter) {
            ImportSheet(onlyLatestForHD: router.importerOnlyLatestForHD)
                .environmentObject(router).environmentObject(glasses).environmentObject(assistant).environmentObject(gallery)
        }
        .onAppear {
            glasses.claim()
            expiry.refresh()
        }
    }

    @ViewBuilder
    private func tabContent<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        let selected = router.tab == tab
        content()
            .opacity(selected ? 1 : 0)
            .scaleEffect(selected ? 1 : 0.985)
            .allowsHitTesting(selected)
            .accessibilityHidden(!selected)
    }

    private var floatingTabBar: some View {
        HStack(spacing: 4) {
            ForEach(AppTab.allCases) { tab in
                let selected = router.tab == tab
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { router.tab = tab }
                } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            if tab == .assistant {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(Theme.aiGradient)
                            } else {
                                Image(systemName: selected ? tab.iconSelected : tab.icon)
                                    .font(.system(size: 19, weight: .semibold))
                            }
                        }
                        .frame(height: 24)
                        .scaleEffect(selected ? 1.08 : 1)
                        Text(tab.title)
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    }
                    .foregroundColor(selected ? .white : Theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        ZStack {
                            if selected {
                                Capsule().fill(Color.white.opacity(0.10))
                                    .matchedGeometryEffect(id: "tabHighlight", in: tabNamespace)
                            }
                        }
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Theme.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 18, y: 6)
    }
}

// MARK: - Piezas comunes

struct SectionHeader: View {
    let title: String
    var action: String? = nil
    var onAction: (() -> Void)? = nil

    var body: some View {
        HStack {
            Text(title).font(.system(size: 20, weight: .bold))
            Spacer()
            if let action = action, let onAction = onAction {
                Button(action, action: onAction).font(.system(size: 15, weight: .medium)).foregroundColor(Theme.accent)
            }
        }
    }
}

struct PulsingDot: View {
    var color: Color = .green
    @State private var animate = false
    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.35)).frame(width: 14, height: 14)
                .scaleEffect(animate ? 1.6 : 0.8).opacity(animate ? 0 : 1)
            Circle().fill(color).frame(width: 8, height: 8)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { animate = true }
        }
    }
}

/// Anillo de colores que gira mientras la IA escucha o piensa.
struct AIOrb: View {
    var active: Bool
    var size: CGFloat = 54
    @State private var rotate = false
    @State private var breathe = false

    var body: some View {
        ZStack {
            Circle()
                .fill(AngularGradient(colors: [Color(red: 0.31, green: 0.45, blue: 1.0), Color(red: 0.62, green: 0.35, blue: 0.98),
                                               Color(red: 0.10, green: 0.76, blue: 0.96), Color(red: 0.31, green: 0.45, blue: 1.0)],
                                      center: .center))
                .rotationEffect(.degrees(rotate ? 360 : 0))
                .blur(radius: active ? 6 : 2)
                .scaleEffect(breathe ? 1.08 : 0.94)
            Circle().fill(Color.black).padding(size * 0.12)
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(Theme.aiGradient)
        }
        .frame(width: size, height: size)
        .onAppear {
            withAnimation(.linear(duration: 3).repeatForever(autoreverses: false)) { rotate = true }
            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { breathe = true }
        }
        .opacity(active ? 1 : 0.85)
    }
}

/// Hoja para compartir (iOS 15 no tiene ShareLink).
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Pantalla de búsqueda y vinculación de lentes (la del SDK), dentro de su propio navegador.
struct ScanScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController {
        let nav = UINavigationController(rootViewController: QCScanViewController())
        nav.overrideUserInterfaceStyle = .dark
        return nav
    }
    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}

/// Herramientas avanzadas del SDK (pantalla original de pruebas).
struct AdvancedToolsScreen: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController {
        let nav = UINavigationController(rootViewController: ViewController())
        nav.overrideUserInterfaceStyle = .dark
        return nav
    }
    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}
