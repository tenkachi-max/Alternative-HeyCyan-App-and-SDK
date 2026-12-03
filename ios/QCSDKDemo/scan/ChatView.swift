//
//  ChatView.swift
//  Pestaña IA: conversación con burbujas, fotos dentro del chat, texto o voz.
//

import SwiftUI
import PhotosUI

struct ChatView: View {
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var assistant: AssistantModel
    @EnvironmentObject var glasses: GlassesModel

    @State private var text = ""
    @State private var attachedImage: UIImage?
    @State private var showPicker = false
    @State private var viewerImage: IdentifiableImage?
    @State private var confirmClear = false
    // Las hojas de corregir y compartir van aquí y no en cada burbuja: al abrirse el teclado el chat
    // se reacomoda, la burbuja se vuelve a dibujar y la hoja se cerraba y se volvía a abrir sola.
    @State private var correctingEntry: ChatEntry?
    @State private var sharing: ShareItems?
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            topBar
            messages
            inputBar
        }
        .background(AmbientBackground())
        .sheet(isPresented: $showPicker) {
            PhotoPicker { image in withAnimation(.spring()) { attachedImage = image } }
        }
        .fullScreenCover(item: $viewerImage) { item in ImageViewer(image: item.image) }
        .background(
            // Cada hoja en su propia vista (en iOS 15 varias hojas en la misma vista pueden fallar).
            Color.clear
                .sheet(item: $correctingEntry) { entry in CorrectionSheet(entry: entry) }
                .background(Color.clear.sheet(item: $sharing) { item in ShareSheet(items: item.items) })
        )
        .confirmationDialog("¿Empezar una conversación nueva?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Nueva conversación") { ClaudeBridge.shared().resetConversation() }
            Button("Borrar todo el historial", role: .destructive) {
                ClaudeBridge.shared().clearEntries()
                ClaudeBridge.shared().resetConversation()
            }
        } message: {
            Text("La IA olvida el contexto. El historial sigue guardado salvo que lo borres.")
        }
    }

    // MARK: Barra superior

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                inputFocused = false
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { router.tab = .devices }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold))
                    .glassCircle()
            }
            Spacer()
            HStack(spacing: 8) {
                AIOrb(active: assistant.busy, size: 26)
                Text("Asistente").font(.system(size: 17, weight: .semibold))
            }
            Spacer()
            Button { confirmClear = true } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 17, weight: .semibold))
                    .glassCircle()
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: Mensajes

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 14) {
                    if assistant.entries.isEmpty {
                        emptyState.padding(.top, 40)
                    }
                    ForEach(assistant.entries) { entry in
                        MessagePair(entry: entry,
                                    onImageTap: { image in viewerImage = IdentifiableImage(image: image) },
                                    onCorrect: { inputFocused = false; correctingEntry = $0 },
                                    onShare: { sharing = ShareItems(items: $0) })
                            .id(entry.id)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                    }
                    if assistant.busy || !assistant.status.isEmpty {
                        LiveStatusBubble(status: assistant.status, busy: assistant.busy)
                            .id("status")
                            .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottomLeading)))
                    }
                    Color.clear.frame(height: 6).id("bottom")
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: assistant.entries)
                .animation(.easeInOut(duration: 0.25), value: assistant.status)
            }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: assistant.entries.count) { _ in
                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: assistant.status) { _ in
                withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: router.tab) { tab in
                if tab == .assistant { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onTapGesture { inputFocused = false }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            AIOrb(active: true, size: 86)
            Text("¿En qué te ayudo?").font(.system(size: 26, weight: .bold))
            Text("Pregúntame lo que quieras, muéstrame algo con los lentes o pídeme que anote, traduzca o busque.")
                .font(.system(size: 15)).foregroundColor(Theme.textSecondary).multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            VStack(spacing: 10) {
                SuggestionRow(icon: "camera.viewfinder", text: "Mira esto y dime qué es") {
                    if glasses.connected { glasses.hub.takeAIPhoto() } else { text = "¿Qué puedes hacer con mis lentes?" }
                }
                SuggestionRow(icon: "cloud.sun.fill", text: "¿Cómo va a estar el clima hoy?") { send("¿Cómo va a estar el clima hoy?") }
                SuggestionRow(icon: "checklist", text: "Recuérdame comprar pan a las 7") { send("Recuérdame comprar pan hoy a las 19:00") }
                SuggestionRow(icon: "mappin.and.ellipse", text: "¿Dónde hay una farmacia cerca?") { send("¿Dónde hay una farmacia cerca?") }
            }
            .padding(.top, 6)
        }
    }

    // MARK: Barra de entrada

    private var inputBar: some View {
        VStack(spacing: 8) {
            if let image = attachedImage {
                HStack {
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Button { withAnimation(.spring()) { attachedImage = nil } } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 20))
                                .foregroundColor(.white).background(Circle().fill(Color.black))
                        }.offset(x: 8, y: -8)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 10) {
                Menu {
                    Button { if glasses.connected { glasses.hub.takeAIPhoto() } } label: { Label("Foto rápida con los lentes", systemImage: "camera.viewfinder") }
                    Button {
                        router.importerOnlyLatestForHD = true
                        router.showImporter = true
                    } label: { Label("Foto HD con los lentes", systemImage: "camera.aperture") }
                    Button { showPicker = true } label: { Label("Foto del iPhone", systemImage: "photo.on.rectangle") }
                    Button { router.showTranslator = true } label: { Label("Traducción en vivo", systemImage: "character.bubble") }
                } label: {
                    Image(systemName: "plus").font(.system(size: 19, weight: .semibold))
                        .glassCircle(size: 42)
                }
                HStack {
                    TextField("Pregunta lo que quieras", text: $text)
                        .focused($inputFocused)
                        .submitLabel(.send)
                        .onSubmit { send(text) }
                }
                .padding(.horizontal, 16).frame(height: 44)
                .lentesGlass(Capsule(), base: Theme.card.opacity(0.5))

                if text.trimmingCharacters(in: .whitespaces).isEmpty && attachedImage == nil {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        if assistant.busy { ClaudeBridge.shared().stop() } else { ClaudeBridge.shared().askByVoice() }
                    } label: {
                        Image(systemName: assistant.busy ? "stop.fill" : "mic.fill").font(.system(size: 18, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(
                                // Micrófono: arcoíris que respira; mientras trabaja, botón de detener de vidrio.
                                ZStack {
                                    if assistant.busy {
                                        Circle().fill(Color.clear).lentesGlass(Circle(), interactive: true)
                                    } else {
                                        LivingCircle(size: 44)
                                    }
                                }
                            )
                    }
                    .transition(.scale.combined(with: .opacity))
                } else {
                    Button { send(text) } label: {
                        Image(systemName: "arrow.up").font(.system(size: 18, weight: .bold))
                            .frame(width: 44, height: 44)
                            .lentesGlass(Circle(), interactive: true, tint: Theme.accent.opacity(0.85))
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: text.isEmpty)
        }
        .padding(.top, 6)
        .background(
            LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func send(_ value: String) {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty || attachedImage != nil else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let data = attachedImage.flatMap { $0.jpegData(compressionQuality: 0.9) }.map { ImageTools.preparedForAPI($0) }
        assistant.ask(clean, image: data, speak: false)
        withAnimation(.spring()) {
            text = ""
            attachedImage = nil
        }
    }
}

// MARK: - Burbujas

struct MessagePair: View {
    let entry: ChatEntry
    let onImageTap: (UIImage) -> Void
    let onCorrect: (ChatEntry) -> Void
    let onShare: ([Any]) -> Void
    @State private var image: UIImage?

    private var shareItems: [Any] {
        var items: [Any] = [entry.question + "\n\n" + entry.answer]
        if let image = image { items.append(image) }
        return items
    }

    var body: some View {
        VStack(spacing: 8) {
            // Pregunta (derecha)
            VStack(alignment: .trailing, spacing: 6) {
                if let image = image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 200, height: 150).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .onTapGesture { onImageTap(image) }
                }
                if !entry.question.isEmpty {
                    Text(entry.question)
                        .font(.system(size: 16))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Theme.accent.opacity(0.9))
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 50)

            // Respuesta (izquierda)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "sparkles").font(.system(size: 13, weight: .bold))
                    .frame(width: 28, height: 28)
                    .background(Theme.aiGradient).clipShape(Circle())
                VStack(alignment: .leading, spacing: 8) {
                    Text(entry.answer)
                        .font(.system(size: 16))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !entry.actions.isEmpty {
                        Label(entry.actions, systemImage: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.green)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Color.green.opacity(0.12)).clipShape(Capsule())
                    }
                    HStack(spacing: 14) {
                        Text(friendlyDate(entry.date)).font(.system(size: 12)).foregroundColor(Theme.textSecondary)
                        Button { UIPasteboard.general.string = entry.answer; UINotificationFeedbackGenerator().notificationOccurred(.success) } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        Button { onShare(shareItems) } label: { Image(systemName: "square.and.arrow.up") }
                        if !entry.question.isEmpty {
                            Button { onCorrect(entry) } label: {
                                Label("Corregir", systemImage: "character.cursor.ibeam").font(.system(size: 13))
                            }
                        }
                    }
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textSecondary)
                }
                Spacer(minLength: 20)
            }
        }
        .onAppear {
            guard image == nil, entry.imageFile != nil else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let img = entry.image
                DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { image = img } }
            }
        }
    }
}

struct ShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

// MARK: - Corregir lo que se entendió

/// Corrige el texto de una pregunta mal entendida. Las palabras cambiadas se guardan como
/// correcciones de voz y se aplican solas en las próximas preguntas.
struct CorrectionSheet: View {
    let entry: ChatEntry
    @Environment(\.presentationMode) private var presentationMode
    @State private var text = ""
    @State private var learned: [String] = []
    @State private var saved = false

    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("Lo que entendió"), footer: Text("Corrige las palabras mal escritas o mal entendidas. La app aprende el cambio y lo arregla sola la próxima vez que lo digas.")) {
                    Text(entry.question).foregroundColor(Theme.textSecondary)
                }
                Section(header: Text("Lo que dijiste")) {
                    TextEditor(text: $text)
                        .frame(minHeight: 90)
                }
                if saved {
                    Section(header: Text("Aprendido")) {
                        if learned.isEmpty {
                            Text("No hubo palabras distintas para aprender (solo cambió la puntuación o las mayúsculas).")
                                .foregroundColor(Theme.textSecondary)
                        } else {
                            ForEach(learned, id: \.self) { Text($0) }
                        }
                    }
                }
                Section {
                    Button { save(ask: false) } label: { Label("Guardar corrección", systemImage: "checkmark") }
                        .disabled(clean.isEmpty || clean == entry.question)
                    Button { save(ask: true) } label: { Label("Guardar y volver a preguntar", systemImage: "arrow.clockwise") }
                        .disabled(clean.isEmpty)
                }
            }
            .navigationTitle("Corregir")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(saved ? "Listo" : "Cancelar") { presentationMode.wrappedValue.dismiss() }
                }
            }
            .onAppear { if text.isEmpty { text = entry.question } }
        }
        .lentesSheet()
    }

    private var clean: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save(ask: Bool) {
        let fixed = clean
        guard !fixed.isEmpty else { return }
        if fixed != entry.question {
            learned = VoiceCorrections.shared().learn(from: entry.question, corrected: fixed)
            _ = ClaudeBridge.shared().updateQuestion(fixed, forEntryDated: entry.date)
            GlassesHub.shared().logEvent("Corrección guardada: " + (learned.isEmpty ? "(sin palabras nuevas)" : learned.joined(separator: " · ")))
        }
        saved = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if ask {
            AssistantModel.shared.ask(fixed, image: nil, speak: false)
            presentationMode.wrappedValue.dismiss()
        }
    }
}

struct LiveStatusBubble: View {
    let status: String
    let busy: Bool
    var body: some View {
        HStack(spacing: 10) {
            AIOrb(active: busy, size: 28)
            if busy { TypingDots() }
            Text(status.isEmpty ? "Pensando…" : status)
                .font(.system(size: 15)).foregroundColor(Theme.textSecondary)
            Spacer()
        }
        .padding(.vertical, 4)
    }
}

struct TypingDots: View {
    @State private var on = false
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { i in
                Circle().fill(Color.white.opacity(0.8)).frame(width: 6, height: 6)
                    .opacity(on ? 1 : 0.3)
                    .scaleEffect(on ? 1.15 : 0.75)
                    .animation(.easeInOut(duration: 0.5).repeatForever().delay(Double(i) * 0.18), value: on)
            }
        }
        .onAppear { on = true }
    }
}

struct SuggestionRow: View {
    let icon: String
    let text: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.aiGradient).frame(width: 26)
                Text(text).font(.system(size: 15)).foregroundColor(.white)
                Spacer()
                Image(systemName: "arrow.up.right").font(.system(size: 12)).foregroundColor(Theme.textSecondary)
            }
            .card(padding: 14)
        }
        .buttonStyle(ScaleButtonStyle())
    }
}

// MARK: - Visor y selector de fotos

struct IdentifiableImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct ImageViewer: View {
    let image: UIImage
    @Environment(\.presentationMode) private var presentationMode
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var showShare = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image).resizable().scaledToFit()
                .scaleEffect(scale).offset(offset)
                .gesture(MagnificationGesture()
                    .onChanged { scale = max(1, lastScale * $0) }
                    .onEnded { _ in lastScale = scale; if scale <= 1.01 { withAnimation(.spring()) { offset = .zero } } })
                .simultaneousGesture(DragGesture()
                    .onChanged { v in
                        if scale > 1 { offset = v.translation } else { offset = CGSize(width: 0, height: v.translation.height) }
                    }
                    .onEnded { v in
                        if scale <= 1 && abs(v.translation.height) > 120 { presentationMode.wrappedValue.dismiss() }
                        else if scale <= 1 { withAnimation(.spring()) { offset = .zero } }
                    })
                .onTapGesture(count: 2) {
                    withAnimation(.spring()) {
                        if scale > 1 { scale = 1; lastScale = 1; offset = .zero } else { scale = 2.5; lastScale = 2.5 }
                    }
                }
            HStack(spacing: 12) {
                Button { showShare = true } label: {
                    Image(systemName: "square.and.arrow.up").frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
                }
                Button { presentationMode.wrappedValue.dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 40, height: 40).background(.ultraThinMaterial, in: Circle())
                }
            }
            .foregroundColor(.white).padding()
        }
        .sheet(isPresented: $showShare) { ShareSheet(items: [image]) }
    }
}

struct PhotoPicker: UIViewControllerRepresentable {
    let onPick: (UIImage) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: (UIImage) -> Void
        init(onPick: @escaping (UIImage) -> Void) { self.onPick = onPick }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                if let image = object as? UIImage { DispatchQueue.main.async { self.onPick(image) } }
            }
        }
    }
}
