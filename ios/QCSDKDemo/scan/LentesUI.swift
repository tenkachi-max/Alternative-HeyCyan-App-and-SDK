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
        ClaudeBridge.shared().modernSpeech = ModernSpeech.shared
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
    @State private var barWidth: CGFloat = 0
    /// Posición del dedo sobre la barra (nil = no se está tocando).
    @State private var dragX: CGFloat?
    @State private var hoverTab: AppTab?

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
            .environment(\.lentesAnimationsActive, selected)
    }

    // MARK: Barra de pestañas con lupa de cristal
    //
    // Como la barra de iOS 26: al tocarla aparece una burbuja de cristal más grande que sigue el
    // dedo, los íconos que quedan debajo se agrandan, vibra suave al pasar de una pestaña a otra
    // y al soltar se elige la pestaña que quedó bajo el dedo.

    private let barPadding: CGFloat = 6
    private let tabSpacing: CGFloat = 4

    private var tabWidth: CGFloat {
        let n = CGFloat(AppTab.allCases.count)
        return max(0, (barWidth - barPadding * 2 - tabSpacing * (n - 1)) / n)
    }

    private func tabCenter(_ tab: AppTab) -> CGFloat {
        let i = CGFloat(AppTab.allCases.firstIndex(of: tab) ?? 0)
        return barPadding + i * (tabWidth + tabSpacing) + tabWidth / 2
    }

    private func clampedX(_ x: CGFloat) -> CGFloat {
        min(max(x, barPadding + tabWidth / 2), max(barPadding + tabWidth / 2, barWidth - barPadding - tabWidth / 2))
    }

    private func tab(at x: CGFloat) -> AppTab {
        let cases = AppTab.allCases
        guard tabWidth > 0 else { return router.tab }
        let i = Int(((x - barPadding) / (tabWidth + tabSpacing)).rounded(.down))
        return cases[min(max(i, 0), cases.count - 1)]
    }

    /// Cuánto se agranda cada pestaña: la que está bajo el dedo, más; las vecinas, un poco.
    private func magnification(_ tab: AppTab) -> CGFloat {
        guard let x = dragX, tabWidth > 0 else { return router.tab == tab ? 1.06 : 1 }
        let d = abs(tabCenter(tab) - clampedX(x)) / (tabWidth + tabSpacing)
        return 1 + 0.26 * max(0, 1 - d)
    }

    private func selectTab(_ tab: AppTab) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
            dragX = nil
            hoverTab = nil
            router.tab = tab
        }
    }

    private var floatingTabBar: some View {
        let dragging = dragX != nil
        let lensX = dragX.map(clampedX) ?? tabCenter(router.tab)
        return HStack(spacing: tabSpacing) {
            ForEach(AppTab.allCases) { tab in
                tabLabel(tab, lit: dragging ? hoverTab == tab : router.tab == tab)
                    .scaleEffect(magnification(tab))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(router.tab == tab ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { selectTab(tab) }
            }
        }
        .padding(barPadding)
        .background(
            // Burbuja de la pestaña elegida (bajo los íconos). Mientras se arrastra, sigue al dedo.
            GeometryReader { g in
                Capsule()
                    .fill(Color.white.opacity(dragging ? 0.10 : 0.13))
                    .overlay(Capsule().stroke(LinearGradient(colors: [Color.white.opacity(0.30), Color.white.opacity(0.06)],
                                                             startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .frame(width: tabWidth, height: max(0, g.size.height - barPadding * 2))
                    .position(x: lensX, y: g.size.height / 2)
                    .opacity(barWidth > 0 ? 1 : 0)
                    .onAppear { barWidth = g.size.width }
                    .onChange(of: g.size.width) { barWidth = $0 }
            }
        )
        .lentesGlass(Capsule(), shadow: true)
        .overlay(
            // La lupa de cristal: más grande que la barra, encima de los íconos.
            GeometryReader { g in
                if dragging {
                    TabLens()
                        .frame(width: tabWidth * 1.18, height: g.size.height + 10)
                        .position(x: lensX, y: g.size.height / 2)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            .allowsHitTesting(false)
        )
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let x = value.location.x
                    let over = tab(at: x)
                    if hoverTab != over {
                        if hoverTab != nil { UISelectionFeedbackGenerator().selectionChanged() }
                        hoverTab = over
                    }
                    withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.78)) { dragX = x }
                }
                .onEnded { value in selectTab(tab(at: value.location.x)) }
        )
    }

    private func tabLabel(_ tab: AppTab, lit: Bool) -> some View {
        VStack(spacing: 3) {
            ZStack {
                if tab == .assistant {
                    // Ícono de la IA con el arcoíris vivo.
                    LivingGradient(breathing: true)
                        .frame(width: 30, height: 30)
                        .mask(Image(systemName: tab.icon).font(.system(size: 20, weight: .semibold)))
                } else {
                    Image(systemName: lit ? tab.iconSelected : tab.icon)
                        .font(.system(size: 19, weight: .semibold))
                }
            }
            .frame(height: 24)
            Text(tab.title)
                .font(.system(size: 11, weight: lit ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundColor(lit ? .white : Theme.textSecondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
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
                .fill(AngularGradient(colors: Theme.rainbow, center: .center))
                .hueRotation(.degrees(breathe ? 25 : -25))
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
