import EddyKit
import SwiftUI

struct MobileGallery: View {
    let engine: EddyEngine
    let scope: GalleryScopeView
    let unreadOnly: Bool
    let rowHeight: CGFloat
    let revision: Int
    let changed: () -> Void

    private struct Selection: Hashable {
        let engine: ObjectIdentifier
        let scope: GalleryScopeView
        let unreadOnly: Bool
    }

    var body: some View {
        GalleryGrid(listing: GalleryListing(engine: engine, scope: scope, unreadOnly: unreadOnly, changed: changed),
                    rowHeight: rowHeight, revision: revision)
            .id(Selection(engine: ObjectIdentifier(engine), scope: scope, unreadOnly: unreadOnly))
    }
}

private struct GalleryGrid: View {
    @State var listing: GalleryListing
    let rowHeight: CGFloat
    let revision: Int
    @Environment(\.displayScale) private var scale
    @State private var viewport: CGFloat = 0
    @State private var rowsAbove = 0
    @State private var opened: GalleryPost?
    @State private var lastViewed: String?
    @State private var tile: (id: String, frame: CGRect)?
    @State private var hideTile = false

    var body: some View {
        let rows = listing.rows
        let pixels = min(1800, max(320, Int(rowHeight * 2 * scale)))
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: GalleryRow.gap) {
                    ForEach(rows) { row in
                        HStack(spacing: GalleryRow.gap) {
                            ForEach(row.cells) { cell in
                                GalleryTile(listing: listing, post: cell.post, pixels: pixels) {
                                    listing.setViewing(true)
                                    lastViewed = cell.id
                                    opened = cell.post
                                }
                                .frame(width: cell.width, height: row.height)
                                .opacity(hideTile && cell.id == lastViewed ? 0 : 1)
                                .onGeometryChange(for: CGRect?.self) { geometry in
                                    cell.id == lastViewed ? geometry.frame(in: .global) : nil
                                } action: { frame in
                                    if let frame, cell.id == lastViewed { tile = (cell.id, frame) }
                                }
                            }
                        }
                    }
                    if listing.failed {
                        if !rows.isEmpty {
                            Button("Try Again", systemImage: "arrow.clockwise") { listing.refresh() }
                                .frame(maxWidth: .infinity)
                                .padding()
                        }
                    } else if listing.hasMore {
                        ProgressView().frame(maxWidth: .infinity).padding()
                            .id(rows.count)
                            .onAppear { listing.loadMore() }
                    }
                }
                .padding(GalleryRow.margin)
            }
            .overlay {
                if rows.isEmpty, !listing.loading {
                    if listing.failed {
                        ContentUnavailableView {
                            Label("Couldn’t Load Gallery", systemImage: "exclamationmark.triangle")
                        } actions: {
                            Button("Try Again") { listing.refresh() }
                        }
                    } else if !listing.hasMore {
                        ContentUnavailableView("No Media", systemImage: "photo.on.rectangle.angled",
                            description: Text("Save a media link or choose Show in Gallery on a subscription or folder."))
                    }
                }
            }
            .onChange(of: revision, initial: true) { listing.refresh() }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                viewport = width
                listing.resize(width: width, height: rowHeight)
                if let lastViewed {
                    DispatchQueue.main.async { reveal(lastViewed, proxy: proxy) }
                }
            }
            .onChange(of: rowHeight) {
                let item = rows.indices.contains(rowsAbove) ? rows[rowsAbove].cells.first?.id : nil
                listing.resize(width: viewport, height: rowHeight)
                if let item {
                    DispatchQueue.main.async { reveal(item, proxy: proxy, anchor: .top) }
                }
            }
            .onScrollPhaseChange { _, phase in
                listing.setScrolling(phase == .interacting || phase == .decelerating)
            }
            .onScrollGeometryChange(for: Int.self) { geometry in
                GalleryRow.passed(rows, y: geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { before, now in
                rowsAbove = now
                guard listing.scrolling, opened == nil, now > before else { return }
                for row in rows.prefix(now).dropFirst(before) {
                    for cell in row.cells { listing.setRead(cell.post, true) }
                }
            }
            .fullScreenCover(item: $opened, onDismiss: {
                listing.setViewing(false)
                if let lastViewed { reveal(lastViewed, proxy: proxy) }
                lastViewed = nil
                tile = nil
                hideTile = false
            }) { first in
                GalleryViewer(listing: listing, currentID: first.id, hideTile: $hideTile, destination: { id in
                    tile?.id == id ? tile?.frame : nil
                }) { id in
                    guard lastViewed != id else { return }
                    lastViewed = id
                    reveal(id, proxy: proxy)
                }
            }
            .alert("Couldn’t Update Media", isPresented: Binding(
                get: { opened == nil && listing.updateFailed },
                set: { listing.updateFailed = $0 }
            )) {}
        }
    }

    private func reveal(_ id: String, proxy: ScrollViewProxy, anchor: UnitPoint? = nil) {
        if let row = listing.rows.first(where: { $0.cells.contains { $0.id == id } }) {
            proxy.scrollTo(row.id, anchor: anchor)
        }
    }
}

private struct GalleryTile: View {
    let listing: GalleryListing
    let post: GalleryPost
    let pixels: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Rectangle()
                .fill(.primary.opacity(0.06))
                .overlay {
                    if let thumbnail = post.thumbnail {
                        GalleryImage(listing: listing, post: post, url: thumbnail, pixels: pixels, thumbnail: true)
                    } else if post.resolving {
                        ProgressView()
                    } else {
                        Text(post.item.title)
                            .font(.footnote.weight(.medium))
                            .lineLimit(3)
                            .padding(10)
                    }
                }
                .clipped()
                .overlay(alignment: .bottomLeading) { badge }
                .overlay(alignment: .topTrailing) {
                    if !post.read {
                        Circle().fill(.tint).frame(width: 10, height: 10)
                            .overlay(Circle().stroke(.white, lineWidth: 1.5))
                            .padding(8)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: GalleryRow.cornerRadius, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onAppear { listing.resolve(post) }
        .accessibilityLabel(post.item.title)
        .accessibilityValue(post.read ? "Read" : "Unread")
        .contextMenu {
            Button(post.starred ? "Unstar" : "Star", systemImage: post.starred ? "star.slash" : "star") {
                listing.toggleStar(post)
            }
            Button(post.read ? "Mark as Unread" : "Mark as Read", systemImage: post.read ? "envelope" : "envelope.open") {
                listing.setRead(post, !post.read)
            }
            if let url = galleryWebURL(post.item.url) {
                Link("Open in Browser", destination: url)
                Button("Copy Link", systemImage: "doc.on.doc") { UIPasteboard.general.url = url }
            }
        }
    }

    @ViewBuilder private var badge: some View {
        if let media = post.media {
            Group {
                if media.status == .needsSignIn {
                    Image(systemName: "lock.fill")
                } else if media.status == .failed && media.items.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                } else if media.items.count > 1 {
                    Label("\(media.items.count)", systemImage: "square.on.square")
                } else if let first = media.items.first, first.kind != .image {
                    if let seconds = first.duration, seconds.isFinite, (0..<86_400).contains(seconds) {
                        Label(String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60), systemImage: "play.fill")
                    } else {
                        Image(systemName: "play.fill")
                    }
                }
            }
            .font(.caption2.bold().monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(.black.opacity(0.62), in: Capsule())
            .padding(6)
        }
    }
}

func galleryWebURL(_ source: String?) -> URL? {
    guard let source, let url = URL(string: source), let scheme = url.scheme?.lowercased(),
          ["http", "https"].contains(scheme), url.host != nil else { return nil }
    return url
}

/// A task belongs to a particular URL and pixel size. A replaced thumbnail
/// cannot overwrite its successor when the first download eventually finishes.
struct GalleryImage: View {
    let listing: GalleryListing
    let post: GalleryPost
    let url: String
    let pixels: Int
    var thumbnail = false
    @State private var image: UIImage?
    @State private var failed = false
    @State private var retry = 0

    private struct Request: Equatable {
        let url: String
        let pixels: Int
        let retry: Int
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable()
                    .aspectRatio(contentMode: thumbnail ? .fill : .fit)
            } else if failed {
                if thumbnail {
                    Image(systemName: "photo").font(.title2)
                } else {
                    Button("Reload Image", systemImage: "arrow.clockwise") {
                        listing.resolve(post, force: true)
                        retry += 1
                    }
                }
            } else {
                ProgressView()
            }
        }
        .task(id: Request(url: url, pixels: pixels, retry: retry)) {
            failed = false
            let loaded = await listing.images.image(engine: listing.engine, url: url,
                                                    page: post.item.url, pixels: pixels)
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
            if thumbnail {
                if let loaded {
                    listing.noteSize(loaded.size, for: post)
                } else {
                    await listing.verify(post)
                }
            }
        }
    }
}
