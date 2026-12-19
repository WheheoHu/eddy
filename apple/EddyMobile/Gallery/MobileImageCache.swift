import EddyKit
import ImageIO
import UIKit

/// The engine owns the offline cache and supplies the page referrer. Keep only
/// display-sized, decoded images in memory, separately for each open engine.
@MainActor
final class MobileImageCache {
    private let images = NSCache<NSString, UIImage>()
    private weak var owner: EddyEngine?

    init() {
        images.totalCostLimit = 48 * 1024 * 1024
    }

    func image(engine: EddyEngine, url: String, page: String? = nil, pixels: Int) async -> UIImage? {
        if owner !== engine {
            images.removeAllObjects()
            owner = engine
        }
        let key = "\(pixels)\n\(url)\n\(page ?? "")" as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard !Task.isCancelled,
              let source = try? await engine.image(url: url, page: page),
              !Task.isCancelled,
              let image = await Self.decode(source.bytes, pixels: pixels),
              owner === engine else { return nil }
        if let bitmap = image.cgImage {
            images.setObject(image, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
        }
        return image
    }

    static func decode(_ data: Data, pixels: Int) async -> UIImage? {
        let bitmap = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            // ICO files often start with a 16px version. Prefer the largest
            // representation, while still decoding a bounded thumbnail.
            var index = 0
            if data.starts(with: [0, 0, 1, 0]) {
                var largest = 0
                for i in 0 ..< CGImageSourceGetCount(source) {
                    let info = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
                    let width = info?[kCGImagePropertyPixelWidth] as? Int ?? 0
                    if width > largest { (index, largest) = (i, width) }
                }
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, pixels),
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
        }.value
        return bitmap.map { UIImage(cgImage: $0) }
    }
}
