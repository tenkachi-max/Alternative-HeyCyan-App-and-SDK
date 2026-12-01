//
//  LentesWidget.swift
//  Extensión de la app: muestra el estado del asistente en la pantalla bloqueada y en la
//  Dynamic Island (escuchando, pensando, hablando y la última respuesta).
//

import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LentesWidgetBundle: WidgetBundle {
    var body: some Widget {
        LentesLiveActivity()
    }
}

private let accent = Color(red: 0.10, green: 0.76, blue: 0.96)

private func symbol(for phase: String) -> String {
    switch phase {
    case "listening": return "waveform"
    case "thinking": return "sparkles"
    case "speaking": return "speaker.wave.2.fill"
    case "photo": return "camera.fill"
    case "disconnected": return "eyeglasses"
    default: return "checkmark.circle.fill"
    }
}

private func phaseColor(for phase: String) -> Color {
    switch phase {
    case "listening": return .red
    case "thinking": return Color(red: 0.62, green: 0.35, blue: 0.98)
    case "speaking": return accent
    case "photo": return .orange
    case "disconnected": return .gray
    default: return .green
    }
}

struct PhaseIcon: View {
    let phase: String
    var body: some View {
        Image(systemName: symbol(for: phase))
            .foregroundColor(phaseColor(for: phase))
    }
}

struct LentesLockScreenView: View {
    let state: LentesActivityAttributes.ContentState

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(phaseColor(for: state.phase).opacity(0.2)).frame(width: 44, height: 44)
                Image(systemName: symbol(for: state.phase))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(phaseColor(for: state.phase))
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Lentes IA").font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.7))
                    Spacer()
                    if state.battery >= 0 {
                        Label("\(state.battery)%", systemImage: "eyeglasses")
                            .font(.system(size: 12)).foregroundColor(.white.opacity(0.7))
                    }
                }
                Text(state.status).font(.system(size: 17, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                if !state.detail.isEmpty {
                    Text(state.detail).font(.system(size: 14)).foregroundColor(.white.opacity(0.8)).lineLimit(3)
                }
            }
        }
        .padding(14)
    }
}

struct LentesLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LentesActivityAttributes.self) { context in
            LentesLockScreenView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 4) {
                        Image(systemName: "eyeglasses")
                        if context.state.battery >= 0 { Text("\(context.state.battery)%").font(.caption) }
                    }
                    .foregroundColor(.white.opacity(0.8))
                }
                DynamicIslandExpandedRegion(.trailing) {
                    PhaseIcon(phase: context.state.phase).font(.title3)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.status).font(.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if !context.state.detail.isEmpty {
                        Text(context.state.detail).font(.caption).foregroundColor(.white.opacity(0.8)).lineLimit(3)
                    }
                }
            } compactLeading: {
                Image(systemName: "eyeglasses").foregroundColor(accent)
            } compactTrailing: {
                PhaseIcon(phase: context.state.phase)
            } minimal: {
                PhaseIcon(phase: context.state.phase)
            }
            .keylineTint(accent)
        }
    }
}
