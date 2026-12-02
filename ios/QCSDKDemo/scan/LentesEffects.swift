//
//  LentesEffects.swift
//  Efectos visuales: vidrio (Liquid Glass en iOS 26, material translúcido antes), degradados
//  arcoíris que "respiran" y cambian de color, fondo con luces suaves y animaciones de entrada.
//
//  Todo compila con Xcode 16 (iOS 18 SDK, compilación para Sideloadly) y con Xcode 26
//  (TestFlight): el vidrio real solo se usa si el compilador lo conoce (Swift 6.2) y el iPhone
//  tiene iOS 26 o más. Si "Reducir movimiento" está activo, las animaciones se detienen.
//

import SwiftUI

extension Theme {
    /// Colores del arcoíris suave de la IA (el primero se repite al final para que el giro no salte).
    static let rainbow: [Color] = [
        Color(red: 0.31, green: 0.45, blue: 1.0),   // azul
        Color(red: 0.62, green: 0.35, blue: 0.98),  // morado
        Color(red: 0.93, green: 0.38, blue: 0.80),  // rosado
        Color(red: 1.0, green: 0.62, blue: 0.42),   // durazno
        Color(red: 0.10, green: 0.76, blue: 0.96),  // celeste
        Color(red: 0.31, green: 0.45, blue: 1.0),
    ]
}

// MARK: - ¿Animar? (las pestañas ocultas no animan)

private struct LentesAnimationsActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// NO en las pestañas que no se ven: así sus animaciones no gastan batería.
    var lentesAnimationsActive: Bool {
        get { self[LentesAnimationsActiveKey.self] }
        set { self[LentesAnimationsActiveKey.self] = newValue }
    }
}

/// Respiración de 0 a 1 (sube y baja suave) con un período en segundos.
private func breath(_ t: TimeInterval, period: Double) -> Double {
    (sin(t * 2 * .pi / period) + 1) / 2
}

/// Degradado arcoíris en un instante dado: gira, cambia de tono y sube y baja la intensidad.
private func rainbowGradient(at t: TimeInterval, breathing: Bool) -> some View {
    let b = breathing ? breath(t, period: 3.2) : 0.5
    return AngularGradient(colors: Theme.rainbow, center: .center,
                           angle: .degrees((t * 40).truncatingRemainder(dividingBy: 360)))
        .hueRotation(.degrees(22 * sin(t / 4)))
        .saturation(0.85 + 0.3 * b)
        .brightness(-0.07 + 0.14 * b)
}

// MARK: - Degradado vivo

/// Degradado arcoíris que gira lento, va cambiando de color y "respira".
/// Sirve como relleno (`.background(LivingGradient())`) o como máscara de un ícono.
struct LivingGradient: View {
    var breathing = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.lentesAnimationsActive) private var active

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !active)) { context in
            rainbowGradient(at: context.date.timeIntervalSinceReferenceDate, breathing: breathing)
        }
    }
}

/// Círculo arcoíris con brillo que respira detrás (el "pulmón"): para los botones de la IA.
struct LivingCircle: View {
    var size: CGFloat
    var glow = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.lentesAnimationsActive) private var active

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let b = breath(t, period: 3.2)
            ZStack {
                if glow {
                    rainbowGradient(at: t, breathing: true)
                        .clipShape(Circle())
                        .frame(width: size, height: size)
                        .blur(radius: size * 0.3)
                        .opacity(0.30 + 0.45 * b)
                        .scaleEffect(0.95 + 0.18 * b)
                }
                rainbowGradient(at: t, breathing: true)
                    .clipShape(Circle())
                    .frame(width: size, height: size)
                    .scaleEffect(0.98 + 0.04 * b)
                    .overlay(
                        // Reflejo de vidrio en el borde superior.
                        Circle().stroke(LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.0), Color.white.opacity(0.18)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 1)
                            .frame(width: size, height: size)
                    )
            }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Fondo con luces

/// Fondo negro con tres luces de color muy suaves que se mueven lento. Le da al vidrio algo que
/// refractar (sobre negro puro el vidrio casi no se nota).
struct AmbientBackground: View {
    var intensity: Double = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.lentesAnimationsActive) private var active

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion || !active)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                let pulse = 0.85 + 0.15 * breath(t, period: 7)
                ZStack {
                    Theme.background
                    light(Color(red: 0.31, green: 0.45, blue: 1.0), opacity: 0.30 * pulse,
                          x: w * (0.12 + 0.14 * sin(t / 9)), y: h * (0.10 + 0.06 * cos(t / 11)), diameter: w * 1.15)
                    light(Color(red: 0.62, green: 0.35, blue: 0.98), opacity: 0.24 * pulse,
                          x: w * (0.92 + 0.10 * cos(t / 13)), y: h * (0.48 + 0.08 * sin(t / 10)), diameter: w * 1.05)
                    light(Color(red: 0.10, green: 0.76, blue: 0.96), opacity: 0.20 * pulse,
                          x: w * (0.30 + 0.16 * sin(t / 12 + 1)), y: h * (0.95 + 0.04 * cos(t / 8)), diameter: w * 1.0)
                }
            }
        }
        .opacity(intensity)
        .ignoresSafeArea()
    }

    private func light(_ color: Color, opacity: Double, x: CGFloat, y: CGFloat, diameter: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color.opacity(opacity), color.opacity(opacity * 0.35), color.opacity(0)],
                                 center: .center, startRadius: 0, endRadius: diameter / 2))
            .frame(width: diameter, height: diameter)
            .position(x: x, y: y)
    }
}

// MARK: - Vidrio

/// Respaldo del vidrio para iOS anteriores a 26 (o la compilación con Xcode 16): material
/// translúcido con un borde que brilla arriba.
struct GlassFallback<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color?
    var base: Color?
    var shadow = false

    func body(content: Content) -> some View {
        content
            .background(shape.fill(tint ?? base ?? Color.white.opacity(0.05)))
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.stroke(LinearGradient(colors: [Color.white.opacity(0.30), Color.white.opacity(0.05), Color.white.opacity(0.14)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .shadow(color: .black.opacity(shadow ? 0.45 : 0), radius: 18, y: 6)
    }
}

extension View {
    /// Vidrio de Apple (Liquid Glass) en iOS 26; antes, material translúcido.
    /// - interactive: el vidrio reacciona al tocarlo (iOS 26).
    /// - tint: vidrio de color (botón principal). En el respaldo se pinta con ese color.
    /// - base: color de fondo del respaldo (para tarjetas que deben verse sobre negro).
    @ViewBuilder
    func lentesGlass<S: Shape>(_ shape: S, interactive: Bool = false, tint: Color? = nil,
                               base: Color? = nil, shadow: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint = tint {
                self.glassEffect(Glass.regular.tint(tint).interactive(interactive), in: shape)
            } else {
                self.glassEffect(Glass.regular.interactive(interactive), in: shape)
            }
        } else {
            self.modifier(GlassFallback(shape: shape, tint: tint, base: base, shadow: shadow))
        }
        #else
        self.modifier(GlassFallback(shape: shape, tint: tint, base: base, shadow: shadow))
        #endif
    }

    /// Botón redondo de vidrio (los de las barras superiores).
    func glassCircle(size: CGFloat = 40) -> some View {
        self.frame(width: size, height: size)
            .contentShape(Circle())
            .lentesGlass(Circle(), interactive: true)
    }

    /// Lista sin el fondo gris del sistema, sobre el fondo con luces (iOS 16+; en iOS 15 queda igual).
    @ViewBuilder
    func lentesListBackground() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden).background(AmbientBackground(intensity: 0.8))
        } else {
            self
        }
    }

    /// Entra subiendo y apareciendo (con un pequeño retraso para escalonar las secciones).
    func riseIn(delay: Double = 0) -> some View { modifier(RiseIn(delay: delay)) }
}

struct RiseIn: ViewModifier {
    let delay: Double
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 18)
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(response: 0.55, dampingFraction: 0.82).delay(delay)) { shown = true }
            }
    }
}

// MARK: - Lupa de la barra de pestañas

/// Burbuja de cristal que sigue el dedo sobre la barra de pestañas. En iOS 26 es vidrio "claro"
/// de Apple (deja ver los íconos de abajo con el borde que refracta); antes, una burbuja con
/// reflejos dibujados.
struct TabLens: View {
    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Capsule()
                .fill(Color.white.opacity(0.04))
                .glassEffect(Glass.clear, in: Capsule())
                .overlay(highlight)
        } else {
            fallback
        }
        #else
        fallback
        #endif
    }

    private var highlight: some View {
        Capsule().stroke(LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.08), Color.white.opacity(0.25)],
                                        startPoint: .top, endPoint: .bottom), lineWidth: 1.2)
    }

    private var fallback: some View {
        Capsule()
            .fill(LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom))
            .overlay(highlight)
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}
