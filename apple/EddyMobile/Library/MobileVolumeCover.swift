import EddyKit
import PDFKit
import SwiftUI

struct MobileVolumeCover: View {
    @Environment(MobileModel.self) private var model
    let images: MobileImageCache
    let volume: MobileVolume
    let selected: Bool

    // A site's small icon is a publisher's mark, never the full-size artwork.
    private enum Artwork {
        case original(UIImage)
        case picture(UIImage)
        case logo(UIImage)
    }

    @State private var artwork: Artwork?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.cover, style: .continuous)
        coverColor
            .aspectRatio(0.76, contentMode: .fit)
            .overlay {
                GeometryReader { bounds in
                    let width = bounds.size.width
                    switch artwork {
                    case .original(let image):
                        Color.white.overlay {
                            Image(uiImage: image).resizable().scaledToFit()
                        }
                    case .picture(let image):
                        VStack(spacing: 0) {
                            if volume.source != nil { masthead(width) }
                            Color.clear.overlay {
                                Image(uiImage: image).resizable().scaledToFill()
                            }.clipped()
                            if volume.source == nil { masthead(width) }
                        }
                    case .logo(let icon):
                        typesetCover(width, logo: icon)
                    case nil:
                        typesetCover(width)
                    }
                }
                .foregroundStyle(.white)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
            .overlay(shape.inset(by: -3).stroke(selected ? Theme.accent : Color.clear, lineWidth: 2))
            .task(id: "\(ObjectIdentifier(model)):\(volume.id):\(volume.updated):\(volume.entry?.cover ?? "")") {
                artwork = nil
                let result = await loadArtwork()
                if !Task.isCancelled { artwork = result }
            }
    }

    /// Deterministic so the same book keeps its colour between launches.
    private var coverColor: Color {
        let inks: [UInt32] = [0x264653, 0x5E3A4C, 0x2B5B84, 0x3A6B5C, 0x7A4E3B, 0x5B4B8A, 0x8D3B3B]
        let index = volume.id.utf8.reduce(0) { ($0 * 31 + Int($1)) % inks.count }
        return Color(hex: inks[index])
    }

    private func imprint(_ width: CGFloat) -> some View {
        HStack(spacing: 5) {
            Image(systemName: volume.symbol)
            Text(volume.kindName.uppercased()).lineLimit(1).minimumScaleFactor(0.75)
        }
        .font(.system(size: width * 0.06, weight: .semibold, design: .monospaced))
        .foregroundStyle(.white.opacity(0.88))
    }

    private func masthead(_ width: CGFloat) -> some View {
        let journal = volume.source != nil
        return VStack(alignment: .leading, spacing: 5) {
            imprint(width)
            Text(volume.title)
                .font(.system(size: width * (journal ? 0.148 : 0.105),
                              weight: journal ? .black : .bold, design: journal ? .serif : .default))
                .tracking(-width * 0.005)
                .lineLimit(journal ? 2 : 3)
                .minimumScaleFactor(0.68)
        }
        .padding(width * 0.068)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func typesetCover(_ width: CGFloat, logo: UIImage? = nil) -> some View {
        VStack(alignment: .leading, spacing: width * 0.055) {
            if let logo {
                Image(uiImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(width: width * 0.19, height: width * 0.19)
                    .padding(3)
                    .background(.white, in: RoundedRectangle(cornerRadius: 6))
            } else {
                imprint(width)
            }
            Rectangle().fill(.white.opacity(0.58)).frame(height: 1)
            Text(volume.title)
                .font(.system(size: width * 0.127, weight: .bold, design: .serif))
                .lineLimit(logo == nil ? 5 : 4)
                .minimumScaleFactor(0.7)
            if !volume.byline.isEmpty {
                Text(volume.byline)
                    .font(.system(size: width * 0.072, weight: .medium))
                    .lineLimit(2)
                    .foregroundStyle(.white.opacity(0.85))
            }
            Spacer(minLength: 0)
        }
        .padding(width * 0.085)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .bottomTrailing) {
            ZStack {
                ForEach(0..<7) { page in
                    Rectangle()
                        .stroke(.white.opacity(0.38), lineWidth: 1)
                        .rotationEffect(.degrees(Double(page) * 7))
                }
            }
            .frame(width: width * 0.72, height: width * 0.47)
            .offset(x: width * 0.13, y: width * 0.32)
        }
    }

    private func loadArtwork() async -> Artwork? {
        guard let engine = model.engine, !Task.isCancelled else { return nil }
        if let source = volume.source {
            // Gallery thumbnails are already extracted from the feed. Never
            // open an article just to find an illustration for a periodical.
            if source.gallery {
                let entries = await Task.detached(priority: .utility) { [engine] in
                    try? engine.galleryItems(scope: .source(id: source.id), unreadOnly: false, limit: 4, offset: 0)
                }.value
                if let article = entries?.first(where: { $0.thumbnail != nil }),
                   let url = article.thumbnail,
                   let image = await images.image(engine: engine, url: url, page: article.item.url, pixels: 640) {
                    return .picture(image)
                }
            }
            guard !Task.isCancelled, let icon = await model.feedIcons.icon(for: source.id) else { return nil }
            return .logo(icon.image)
        }

        guard let entry = volume.entry else { return nil }
        if let cover = entry.cover, let image = await images.image(engine: engine, url: cover, pixels: 800) {
            return .original(image)
        }
        guard !Task.isCancelled else { return nil }
        switch entry.kind {
        case .pdf:
            guard let path = try? await engine.contentFile(itemId: entry.id), !Task.isCancelled else { return nil }
            let thumbnail = await Task.detached(priority: .utility) {
                PDFDocument(url: URL(fileURLWithPath: path))?.page(at: 0)?
                    .thumbnail(of: CGSize(width: 300, height: 450), for: .cropBox)
            }.value
            return thumbnail.map(Artwork.original)
        case .webPage:
            guard let document = try? await engine.document(itemId: entry.id) else { return nil }
            for block in document.blocks {
                if case let .image(src, _, _, _, _) = block.kind {
                    return await images.image(engine: engine, url: src, page: entry.url, pixels: 640).map(Artwork.picture)
                }
            }
            return nil
        case .media:
            guard let media = try? await engine.resolveMedia(itemId: entry.id, force: false),
                  let url = media.thumbnail ?? media.items.first?.poster ?? media.items.first(where: { $0.kind == .image })?.src
            else { return nil }
            return await images.image(engine: engine, url: url, page: entry.url, pixels: 640).map(Artwork.picture)
        case .book, .webSeries:
            return nil
        }
    }
}
