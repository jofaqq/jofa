import AppKit
import QuickLookThumbnailing

/// 异步生成并缓存缩略图
final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private let cache = NSCache<NSString, NSImage>()

    private init() { cache.countLimit = 800 }

    func thumbnail(for item: FileItem, size: CGFloat, completion: @escaping (NSImage) -> Void) {
        let bucket = max(32, (size / 32).rounded(.up) * 32)
        let stamp = item.modificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(item.url.path)|\(Int(bucket))|\(stamp)" as NSString

        if let hit = cache.object(forKey: key) {
            completion(hit)
            return
        }

        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url, size: CGSize(width: bucket, height: bucket),
            scale: scale, representationTypes: .all
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, _ in
            guard let image = representation?.nsImage else { return }
            DispatchQueue.main.async {
                self?.cache.setObject(image, forKey: key)
                completion(image)
            }
        }
    }
}
