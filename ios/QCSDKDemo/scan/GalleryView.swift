//
//  GalleryView.swift
//  Pestaña Galería: fotos y videos importados de los lentes.
//

import SwiftUI
import AVKit

struct GalleryView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "Todo", photos = "Fotos", videos = "Videos"
        var id: String { rawValue }
    }

    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var gallery: GalleryStore
    @EnvironmentObject var glasses: GlassesModel
    @State private var filter: Filter = .all
    @State private var selected: GalleryItem?
    @State private var showRecordings = false
    @ObservedObject private var recordings = RecordingStore.shared
    @Namespace private var filterNamespace

    private var filtered: [GalleryItem] {
        switch filter {
        case .all: return gallery.items
        case .photos: return gallery.items.filter { $0.kind == .photo }
        case .videos: return gallery.items.filter { $0.kind == .video }
        }
    }

    struct DaySection: Identifiable {
        let id: String
        let items: [GalleryItem]
    }

    /// Agrupa por día, como la galería de los lentes de Meta.
    private var sections: [DaySection] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_CL")
        f.dateFormat = "EEEE d 'de' MMMM"
        var order: [String] = []
        var groups: [String: [GalleryItem]] = [:]
        for item in filtered {
            let key: String
            if Calendar.current.isDateInToday(item.date) { key = "Hoy" }
            else if Calendar.current.isDateInYesterday(item.date) { key = "Ayer" }
            else { key = f.string(from: item.date).capitalized }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        return order.map { DaySection(id: $0, items: groups[$0] ?? []) }
    }

    var body: some View {
        NavigationView {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    importCard
                    recordingsCard
                    filterBar
                    if filtered.isEmpty {
                        empty
                    } else {
                        ForEach(sections) { section in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(section.id).font(.system(size: 15, weight: .semibold)).foregroundColor(Theme.textSecondary)
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
                                    ForEach(section.items) { item in
                                        GalleryThumb(item: item)
                                            .aspectRatio(1, contentMode: .fill)
                                            .onTapGesture { selected = item }
                                            .contextMenu {
                                                Button { gallery.saveToPhotos(item) { _ in } } label: { Label("Guardar en Fotos", systemImage: "square.and.arrow.down") }
                                                Button(role: .destructive) { gallery.delete(item) } label: { Label("Eliminar", systemImage: "trash") }
                                            }
                                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                                    }
                                }
                            }
                        }
                    }
                    Spacer(minLength: 100)
                }
                .padding(.horizontal, 14)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: filter)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: gallery.items)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Galería")
        }
        .navigationViewStyle(.stack)
        .fullScreenCover(item: $selected) { item in
            MediaDetailView(items: filtered, startID: item.id)
                .environmentObject(gallery)
                .environmentObject(router)
                .environmentObject(AssistantModel.shared)
        }
    }

    private var importCard: some View {
        Button {
            router.importerOnlyLatestForHD = false
            router.showImporter = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Theme.accent.opacity(0.2)).frame(width: 46, height: 46)
                    Image(systemName: "square.and.arrow.down.fill").foregroundColor(Theme.accent).font(.system(size: 19, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Importar desde los lentes").font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                    Text(glasses.connected ? "\(glasses.photoCount) fotos · \(glasses.videoCount) videos · \(glasses.audioCount) audios en los lentes" : "Conecta los lentes para importar")
                        .font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundColor(Theme.textSecondary)
            }
            .card(padding: 14)
        }
        .buttonStyle(ScaleButtonStyle())
        .disabled(!glasses.connected)
        .opacity(glasses.connected ? 1 : 0.6)
    }

    private var recordingsCard: some View {
        Button { showRecordings = true } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(Color.orange.opacity(0.2)).frame(width: 46, height: 46)
                    Image(systemName: "waveform").foregroundColor(.orange).font(.system(size: 19, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Grabaciones de audio").font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                    Text(recordings.items.isEmpty ? "Transcripción y resumen con la IA"
                         : "\(recordings.items.count) grabaciones" + (recordings.items.contains { $0.status == .processing || $0.status == .pending } ? " · procesando…" : ""))
                        .font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundColor(Theme.textSecondary)
            }
            .card(padding: 14)
        }
        .buttonStyle(ScaleButtonStyle())
        .sheet(isPresented: $showRecordings) { RecordingsView() }
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            ForEach(Filter.allCases) { f in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { filter = f }
                } label: {
                    Text(f.rawValue).font(.system(size: 14, weight: .semibold))
                        .foregroundColor(filter == f ? .black : .white)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(
                            ZStack {
                                if filter == f {
                                    Capsule().fill(Color.white).matchedGeometryEffect(id: "filter", in: filterNamespace)
                                } else {
                                    Capsule().fill(Theme.card)
                                }
                            }
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("\(filtered.count)").font(.system(size: 13)).foregroundColor(Theme.textSecondary)
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.stack").font(.system(size: 44)).foregroundColor(Theme.textSecondary)
            Text("Sin fotos ni videos todavía").font(.system(size: 17, weight: .semibold))
            Text("Toma fotos o graba videos con los lentes y luego impórtalos aquí en calidad completa.")
                .font(.system(size: 14)).foregroundColor(Theme.textSecondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

// MARK: - Detalle

struct MediaDetailView: View {
    let items: [GalleryItem]
    @State var currentID: String
    @EnvironmentObject var gallery: GalleryStore
    @EnvironmentObject var router: AppRouter
    @EnvironmentObject var assistant: AssistantModel
    @Environment(\.presentationMode) private var presentationMode
    @State private var showShare = false
    @State private var showAsk = false
    @State private var question = ""
    @State private var savedFlash = false
    @State private var chromeVisible = true
    @State private var confirmDelete = false

    init(items: [GalleryItem], startID: String) {
        self.items = items
        _currentID = State(initialValue: startID)
    }

    private var current: GalleryItem? { items.first { $0.id == currentID } ?? gallery.items.first { $0.id == currentID } }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $currentID) {
                ForEach(items) { item in
                    MediaPage(item: item, url: gallery.url(for: item))
                        .tag(item.id)
                        .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() } }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            if chromeVisible {
                VStack {
                    HStack {
                        Button { presentationMode.wrappedValue.dismiss() } label: {
                            Image(systemName: "chevron.down").font(.system(size: 17, weight: .semibold))
                                .frame(width: 42, height: 42).background(.ultraThinMaterial, in: Circle())
                        }
                        Spacer()
                        if let item = current {
                            Text(friendlyDate(item.date)).font(.system(size: 15, weight: .semibold))
                                .padding(.horizontal, 14).padding(.vertical, 8).background(.ultraThinMaterial, in: Capsule())
                        }
                        Spacer()
                        Color.clear.frame(width: 42, height: 42)
                    }
                    .padding(.horizontal)
                    Spacer()
                    if savedFlash {
                        Label("Guardado en Fotos", systemImage: "checkmark.circle.fill")
                            .padding(.horizontal, 16).padding(.vertical, 10).background(.ultraThinMaterial, in: Capsule())
                            .transition(.scale.combined(with: .opacity))
                    }
                    toolbar
                }
                .foregroundColor(.white)
                .transition(.opacity)
            }
        }
        .sheet(isPresented: $showShare) {
            if let item = current { ShareSheet(items: [gallery.url(for: item)]) }
        }
        .sheet(isPresented: $showAsk) { askSheet }
        .confirmationDialog("¿Eliminar de la galería de la app?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Eliminar", role: .destructive) {
                if let item = current {
                    gallery.delete(item)
                    presentationMode.wrappedValue.dismiss()
                }
            }
        } message: { Text("No se borra de los lentes ni de la app Fotos.") }
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            toolbarButton("square.and.arrow.up", "Compartir") { showShare = true }
            toolbarButton(current?.savedToPhotos == true ? "checkmark.circle.fill" : "square.and.arrow.down", "Guardar") {
                guard let item = current else { return }
                gallery.saveToPhotos(item) { ok in
                    guard ok else { return }
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    withAnimation(.spring()) { savedFlash = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { withAnimation { savedFlash = false } }
                }
            }
            if current?.kind == .photo {
                toolbarButton("sparkles", "Preguntar") { showAsk = true }
            }
            toolbarButton("trash", "Eliminar") { confirmDelete = true }
        }
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private func toolbarButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 19, weight: .semibold))
                Text(title).font(.system(size: 11))
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var askSheet: some View {
        NavigationView {
            VStack(spacing: 16) {
                if let item = current, let image = UIImage(contentsOfFile: gallery.url(for: item).path) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(["¿Qué es esto?", "Tradúcelo al español", "Lee todo el texto", "Descríbelo en detalle"], id: \.self) { chip in
                            Button(chip) { question = chip }
                                .font(.system(size: 14, weight: .medium)).foregroundColor(.white)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(Theme.cardHigh).clipShape(Capsule())
                        }
                    }
                }
                TextField("¿Qué quieres saber de esta foto?", text: $question)
                    .padding(14).background(Theme.cardHigh).clipShape(RoundedRectangle(cornerRadius: 16))
                Button("Preguntar en alta calidad") {
                    guard let item = current, let data = try? Data(contentsOf: gallery.url(for: item)) else { return }
                    assistant.ask(question, image: ImageTools.preparedForAPI(data), speak: false)
                    showAsk = false
                    router.tab = .assistant
                    presentationMode.wrappedValue.dismiss()
                }
                .buttonStyle(PillButtonStyle())
                Spacer()
            }
            .padding(20)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Preguntar a la IA")
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
    }
}

struct MediaPage: View {
    let item: GalleryItem
    let url: URL
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        ZStack {
            if item.kind == .photo {
                if let image = image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .scaleEffect(scale)
                        .gesture(MagnificationGesture()
                            .onChanged { scale = max(1, lastScale * $0) }
                            .onEnded { _ in lastScale = scale })
                        .onTapGesture(count: 2) {
                            withAnimation(.spring()) {
                                scale = scale > 1 ? 1 : 2.5
                                lastScale = scale
                            }
                        }
                } else {
                    ProgressView()
                }
            } else if let player = player {
                VideoPlayer(player: player)
            }
        }
        .onAppear {
            if item.kind == .photo, image == nil {
                DispatchQueue.global(qos: .userInitiated).async {
                    let img = UIImage(contentsOfFile: url.path)
                    DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { image = img } }
                }
            } else if item.kind == .video, player == nil {
                player = AVPlayer(url: url)
            }
        }
        .onDisappear { player?.pause() }
    }
}
