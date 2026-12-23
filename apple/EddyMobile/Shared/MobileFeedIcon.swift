import EddyKit
import SwiftUI

/// Rust looks up the site and keeps the original icon for offline use. One
/// request and one decoded image serve all visible rows for a subscription.
@MainActor @Observable
final class MobileFeedIcons {
    private weak var engine: EddyEngine?
    private let images = NSCache<NSString, MobileSiteIcon>()
    @ObservationIgnored private var pending: [String: Task<MobileSiteIcon?, Never>] = [:]
    @ObservationIgnored private var missing: Set<String> = []
    private(set) var epoch = 0

    init(engine: EddyEngine) {
        self.engine = engine
        images.totalCostLimit = 8 * 1024 * 1024
    }

    func cancelAll() {
        for task in pending.values { task.cancel() }
        pending.removeAll()
        engine = nil
    }

    func cached(_ id: String) -> MobileSiteIcon? {
        images.object(forKey: id as NSString)
    }

    func icon(for id: String) async -> MobileSiteIcon? {
        guard engine != nil else { return nil }
        if let image = cached(id) { return image }
        if missing.contains(id) { return nil }
        if let loading = pending[id] { return await loading.value }
        let loading = Task<MobileSiteIcon?, Never> { [weak engine] in
            guard !Task.isCancelled, let data = try? await engine?.feedIcon(sourceId: id), !Task.isCancelled else { return nil }
            let bitmap = await MobileImageCache.decode(data.bytes, pixels: 128)
            // Some SVG icons are only readable by UIKit.
            guard let image = bitmap ?? (data.mime == "image/svg+xml" ? UIImage(data: data.bytes) : nil) else { return nil }
            return MobileSiteIcon(image: image)
        }
        pending[id] = loading
        let icon = await loading.value
        guard engine != nil else { return nil }
        pending[id] = nil
        if let icon {
            let pixels = icon.image.cgImage
            let cost = (pixels?.bytesPerRow ?? 512) * (pixels?.height ?? 128)
            images.setObject(icon, forKey: id as NSString, cost: cost)
        } else {
            missing.insert(id)
        }
        return icon
    }

    /// Offline misses should not cause a new network request on every scroll.
    /// A successful refresh gives the visible ones a chance to try again.
    func retryMissing() {
        guard !missing.isEmpty else { return }
        missing.removeAll()
        epoch += 1
    }
}

final class MobileSiteIcon {
    enum Ink { case dark, light, mixed }

    let image: UIImage
    let ink: Ink

    init(image: UIImage) {
        self.image = image
        ink = Self.ink(of: image.cgImage)
    }

    // As on Mac, only add a contrasting background to transparent artwork
    // whose visible pixels are almost entirely dark or light.
    private static func ink(of image: CGImage?) -> Ink {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let image,
              let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .mixed }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var solid = 0, dark = 0, light = 0
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 127 {
            solid += 1
            let luma = (0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1])
                        + 0.0722 * Double(pixels[i + 2])) / Double(pixels[i + 3])
            if luma < 0.25 { dark += 1 }
            if luma > 0.85 { light += 1 }
        }
        guard solid * 10 < side * side * 9 else { return .mixed }
        if dark * 10 > solid * 9 { return .dark }
        if light * 10 > solid * 9 { return .light }
        return .mixed
    }
}

struct MobileFeedIcon: View {
    @Environment(MobileModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    let sourceID: String?
    let size: CGFloat
    var fallback = "newspaper"
    @State private var loaded: (id: String, icon: MobileSiteIcon)?

    private struct Request: Equatable {
        let id: String
        let epoch: Int
    }

    var body: some View {
        Group {
            if let sourceID {
                let icon = loaded?.id == sourceID ? loaded?.icon : model.feedIcons.cached(sourceID)
                artwork(icon)
                    .task(id: Request(id: sourceID, epoch: model.feedIcons.epoch)) {
                        guard let icon = await model.feedIcons.icon(for: sourceID), !Task.isCancelled else { return }
                        loaded = (sourceID, icon)
                    }
            } else {
                Image(systemName: fallback)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func artwork(_ icon: MobileSiteIcon?) -> some View {
        if let icon {
            let plate: Color? = switch (icon.ink, scheme) {
            case (.dark, .dark): .white.opacity(0.88)
            case (.light, .light): .black.opacity(0.72)
            default: nil
            }
            Image(uiImage: icon.image)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .padding(plate == nil ? 0 : size * 0.1)
                .frame(width: size, height: size)
                .background(plate ?? .clear)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        } else {
            Image(systemName: fallback)
        }
    }
}
