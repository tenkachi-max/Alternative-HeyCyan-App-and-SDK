//
//  GalleryStore.swift
//  Biblioteca local de fotos y videos importados desde los lentes.
//

import SwiftUI
import AVFoundation
import Photos

struct GalleryItem: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case photo, video }
    let id: String          // nombre del archivo
    let kind: Kind
    let date: Date
    var savedToPhotos: Bool
    var byteCount: Int
}

final class GalleryStore: ObservableObject {
    static let shared = GalleryStore()

    @Published private(set) var items: [GalleryItem] = []   // más reciente primero
    @Published var autoSaveToPhotos: Bool = (UserDefaults.standard.object(forKey: "galeria.autoGuardarEnFotos") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(autoSaveToPhotos, forKey: "galeria.autoGuardarEnFotos") }
    }

    private let fm = FileManager.default
    private var thumbCache = NSCache<NSString, UIImage>()

    let directory: URL
    private let thumbsDirectory: URL
    private let indexURL: URL

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directory = docs.appendingPathComponent("Galeria", isDirectory: true)
        thumbsDirectory = directory.appendingPathComponent(".miniaturas", isDirectory: true)
        indexURL = directory.appendingPathComponent("indice.json")
        try? fm.createDirectory(at: thumbsDirectory, withIntermediateDirectories: true)
        load()
    }

    // MARK: Índice

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([GalleryItem].self, from: data) else { return }
        items = list.filter { fm.fileExists(atPath: url(for: $0).path) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: indexURL, options: .atomic) }
        NotificationCenter.default.post(name: LentesNotification.galleryChanged, object: nil)
    }

    func contains(_ filename: String) -> Bool { items.contains { $0.id == filename } }

    func url(for item: GalleryItem) -> URL { directory.appendingPathComponent(item.id) }

    static func kind(for filename: String) -> GalleryItem.Kind? {
        switch (filename as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "heic": return .photo
        case "mp4", "mov", "m4v": return .video
        default: return nil
        }
    }

    /// Intenta leer la fecha desde el nombre (por ejemplo 20261129_193012.jpg); si no, usa ahora.
    static func date(from filename: String) -> Date {
        let digits = filename.filter { $0.isNumber }
        if digits.count >= 14 {
            let f = DateFormatter()
            f.dateFormat = "yyyyMMddHHmmss"
            f.timeZone = .current
            if let d = f.date(from: String(digits.prefix(14))), abs(d.timeIntervalSinceNow) < 60 * 60 * 24 * 365 * 5 { return d }
        }
        return Date()
    }

    /// Mueve un archivo descargado a la galería y lo registra.
    @discardableResult
    func add(downloadedFile temp: URL, named filename: String) -> GalleryItem? {
        guard let kind = GalleryStore.kind(for: filename) else { return nil }
        let destination = directory.appendingPathComponent(filename)
        try? fm.removeItem(at: destination)
        do { try fm.moveItem(at: temp, to: destination) } catch {
            do { try fm.copyItem(at: temp, to: destination) } catch { return nil }
        }
        let attributes = try? fm.attributesOfItem(atPath: destination.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        let item = GalleryItem(id: filename, kind: kind, date: GalleryStore.date(from: filename), savedToPhotos: false, byteCount: size)
        DispatchQueue.main.async {
            withAnimation(.spring()) {
                self.items.removeAll { $0.id == filename }
                self.items.insert(item, at: 0)
                self.items.sort { $0.date > $1.date }
            }
            self.save()
            if self.autoSaveToPhotos { self.saveToPhotos(item) { _ in } }
        }
        return item
    }

    func delete(_ item: GalleryItem) {
        try? fm.removeItem(at: url(for: item))
        try? fm.removeItem(at: thumbsDirectory.appendingPathComponent(item.id + ".jpg"))
        thumbCache.removeObject(forKey: item.id as NSString)
        withAnimation(.spring()) { items.removeAll { $0.id == item.id } }
        save()
    }

    func deleteAll() {
        for item in items { try? fm.removeItem(at: url(for: item)) }
        try? fm.removeItem(at: thumbsDirectory)
        try? fm.createDirectory(at: thumbsDirectory, withIntermediateDirectories: true)
        thumbCache.removeAllObjects()
        items = []
        save()
    }

    // MARK: Miniaturas

    func thumbnail(for item: GalleryItem, completion: @escaping (UIImage?) -> Void) {
        if let cached = thumbCache.object(forKey: item.id as NSString) { completion(cached); return }
        let thumbURL = thumbsDirectory.appendingPathComponent(item.id + ".jpg")
        let source = url(for: item)
        DispatchQueue.global(qos: .userInitiated).async {
            var image: UIImage?
            if let data = try? Data(contentsOf: thumbURL) {
                image = UIImage(data: data)
            } else if item.kind == .photo, let full = UIImage(contentsOfFile: source.path) {
                image = ImageTools.thumbnail(full)
            } else if item.kind == .video {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 400, height: 400)
                if let cg = try? generator.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil) {
                    image = UIImage(cgImage: cg)
                }
            }
            if let image = image {
                self.thumbCache.setObject(image, forKey: item.id as NSString)
                if !FileManager.default.fileExists(atPath: thumbURL.path), let jpg = image.jpegData(compressionQuality: 0.8) {
                    try? jpg.write(to: thumbURL)
                }
            }
            DispatchQueue.main.async { completion(image) }
        }
    }

    // MARK: Fotos de iOS

    func saveToPhotos(_ item: GalleryItem, completion: @escaping (Bool) -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let fileURL = self.url(for: item)
            PHPhotoLibrary.shared().performChanges({
                if item.kind == .photo {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: fileURL)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
                }
            }) { ok, _ in
                DispatchQueue.main.async {
                    if ok, let i = self.items.firstIndex(where: { $0.id == item.id }) {
                        self.items[i].savedToPhotos = true
                        self.save()
                    }
                    completion(ok)
                }
            }
        }
    }
}

/// Miniatura cuadrada con carga asíncrona y aparición suave.
struct GalleryThumb: View {
    let item: GalleryItem
    @EnvironmentObject var gallery: GalleryStore
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                Theme.cardHigh
                if let image = image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                        .transition(.opacity)
                }
                if item.kind == .video {
                    Image(systemName: "play.fill").font(.system(size: 12, weight: .bold))
                        .padding(6).background(.ultraThinMaterial, in: Circle()).padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .onAppear {
            guard image == nil else { return }
            gallery.thumbnail(for: item) { img in withAnimation(.easeOut(duration: 0.25)) { image = img } }
        }
    }
}
