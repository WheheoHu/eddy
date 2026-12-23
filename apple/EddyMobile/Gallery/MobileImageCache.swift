import EddyKit
import ImageIO
import UIKit

/// The engine owns the offline cache and supplies the page referrer. Keep only
/// display-sized, decoded images in memory, separately for each open engine.
@MainActor
final class MobileImageCache {
    final class Picture: Sendable {
        let image: UIImage
        let naturalSize: CGSize
        let animation: ImageFrames?

        init(image: UIImage, naturalSize: CGSize, animation: ImageFrames?) {
            self.image = image
            self.naturalSize = naturalSize
            self.animation = animation
        }
    }

    private final class Request {
        let key: String
        let url: String
        let page: String?
        let pixels: Int
        let animate: Bool
        var waiters: [UUID: CheckedContinuation<Picture?, Never>] = [:]
        var task: Task<Void, Never>?

        init(url: String, page: String?, pixels: Int, animate: Bool) {
            self.url = url
            self.page = page
            self.pixels = pixels
            self.animate = animate
            key = "\(pixels):\(animate):\(url.utf8.count):\(url)\(page ?? "")"
        }

        func finish(_ result: Picture?) {
            for waiter in waiters.values { waiter.resume(returning: result) }
            waiters.removeAll()
        }
    }

    private let images = NSCache<NSString, Picture>()
    private weak var owner: EddyEngine?
    private var requests: [String: Request] = [:]
    private var queue: [Request] = []
    private var active = 0

    init(maximumMB: Int = 96) {
        let megabytes = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024))
        images.totalCostLimit = min(maximumMB, max(48, megabytes / 48)) * 1024 * 1024
    }

    func image(engine: EddyEngine, url: String, page: String? = nil, pixels: Int) async -> UIImage? {
        await picture(engine: engine, url: url, page: page, pixels: pixels)?.image
    }

    func picture(engine: EddyEngine, url: String, page: String?, pixels: Int, animate: Bool = false) async -> Picture? {
        guard !Task.isCancelled else { return nil }
        if owner !== engine {
            for request in requests.values {
                request.task?.cancel()
                request.finish(nil)
            }
            requests.removeAll()
            queue.removeAll()
            images.removeAllObjects()
            owner = engine
        }
        let new = Request(url: url, page: page, pixels: pixels, animate: animate)
        if let cached = images.object(forKey: new.key as NSString) { return cached }
        let request = requests[new.key] ?? new
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request.waiters[id] = continuation
                if request === new {
                    requests[request.key] = request
                    queue.append(request)
                    startNext()
                }
            }
        } onCancel: {
            Task { @MainActor in
                guard let waiter = request.waiters.removeValue(forKey: id) else { return }
                waiter.resume(returning: nil)
                if request.waiters.isEmpty {
                    self.requests[request.key] = nil
                    request.task?.cancel()
                    self.queue.removeAll { $0 === request }
                }
            }
        }
    }

    private func startNext() {
        guard let owner else { return }
        while active < 3, !queue.isEmpty {
            let request = queue.removeFirst()
            active += 1
            request.task = Task {
                var result: Picture?
                if !Task.isCancelled, let source = try? await owner.image(url: request.url, page: request.page),
                   !Task.isCancelled {
                    result = await Self.thumbnail(source.bytes, pixels: request.pixels, animate: request.animate)
                }
                active -= 1
                defer { startNext() }
                // A canceled load can finish after a new request with the same key.
                guard requests[request.key] === request else { return }
                requests[request.key] = nil
                if let result, result.animation == nil, let bitmap = result.image.cgImage {
                    images.setObject(result, forKey: request.key as NSString, cost: bitmap.bytesPerRow * bitmap.height)
                }
                request.finish(result)
            }
        }
    }

    static func decode(_ data: Data, pixels: Int) async -> UIImage? {
        await thumbnail(data, pixels: pixels, animate: false)?.image
    }

    // Run ImageIO on the cooperative executor, never on the main actor.
    private nonisolated static func thumbnail(_ data: Data, pixels: Int, animate: Bool) async -> Picture? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        // ICO files often start with a 16px version. Prefer the largest
        // representation, while still decoding a bounded thumbnail.
        let icon = data.starts(with: [0, 0, 1, 0])
        var index = 0
        if icon {
            var largest = 0
            for i in 0 ..< CGImageSourceGetCount(source) {
                let info = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
                let width = info?[kCGImagePropertyPixelWidth] as? Int ?? 0
                if width > largest { (index, largest) = (i, width) }
            }
        }
        let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let orientation = info?[kCGImagePropertyOrientation] as? Int ?? 1
        guard let image = ImageFrames.decode(source, at: index, pixels: pixels) else { return nil }
        var natural = image.size
        if let w = info?[kCGImagePropertyPixelWidth] as? Int, let h = info?[kCGImagePropertyPixelHeight] as? Int,
           w > 0, h > 0 {
            natural = (5...8).contains(orientation) ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        }
        let frames = animate && !icon && CGImageSourceGetCount(source) > 1
            ? ImageFrames(source: source, pixels: pixels) : nil
        return Picture(image: image, naturalSize: natural, animation: frames)
    }
}

/// Decode one frame ahead only on the selected fullscreen page. Long GIFs
/// retain their compressed source instead of an array of full-size bitmaps.
actor ImageFrames {
    private let source: CGImageSource
    private let pixels: Int

    init(source: CGImageSource, pixels: Int) {
        self.source = source
        self.pixels = pixels
    }

    static func decode(_ source: CGImageSource, at index: Int, pixels: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, pixels),
        ]
        guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else { return nil }
        return UIImage(cgImage: bitmap)
    }

    func next(after index: Int) -> (image: UIImage, index: Int, delay: TimeInterval)? {
        let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let gif = info?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
            ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
        let next = (index + 1) % CGImageSourceGetCount(source)
        guard !Task.isCancelled, let image = Self.decode(source, at: next, pixels: pixels) else { return nil }
        return (image, next, delay < 0.011 ? 0.1 : delay)
    }
}
