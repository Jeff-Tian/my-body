import UIKit

final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let dirURL: URL
    private let queue = DispatchQueue(label: "com.mybody.thumbnailcache")

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        dirURL = caches.appendingPathComponent("mybody_thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        // Trim cache on init to avoid unbounded growth (50 MB default)
        queue.async { [dirURL] in
            Self.trimDirectory(dirURL: dirURL, maxBytes: 50 * 1024 * 1024)
        }
    }

    func image(for id: UUID, sourceData: Data?) async -> UIImage? {
        let fileURL = dirURL.appendingPathComponent("\(id.uuidString).png")

        if FileManager.default.fileExists(atPath: fileURL.path) {
            return UIImage(contentsOfFile: fileURL.path)
        }

        guard let data = sourceData else { return nil }

        return await withCheckedContinuation { cont in
            queue.async {
                guard let img = UIImage(data: data) else {
                    cont.resume(returning: nil)
                    return
                }
                let thumb = Self.resize(image: img, targetSize: CGSize(width: 200, height: 200))
                if let png = thumb.pngData() {
                    try? png.write(to: fileURL, options: .atomic)
                }
                cont.resume(returning: thumb)
            }
        }
    }

    private static func trimDirectory(dirURL: URL, maxBytes: Int) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: []) else { return }
        var files: [(url: URL, size: Int, date: Date)] = []
        var total = 0
        for url in items {
            let resource = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let size = resource?.fileSize ?? 0
            let date = resource?.contentModificationDate ?? Date.distantPast
            files.append((url, size, date))
            total += size
        }
        guard total > maxBytes else { return }
        // Sort by oldest first
        files.sort { $0.date < $1.date }
        var toRemove = total - maxBytes
        for f in files {
            do {
                try fm.removeItem(at: f.url)
                toRemove -= f.size
                if toRemove <= 0 { break }
            } catch { /* ignore */ }
        }
    }

    private static func resize(image: UIImage, targetSize: CGSize) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}
