import CoreText
import EddyKit
import ImageIO
import SwiftUI
import UIKit
import XCTest
import WebKit
@testable import EddyMobile

final class MobileTests: XCTestCase {
    @MainActor
    func testArticleTitleAndExcerptShareThreeLines() {
        for width: CGFloat in [245, 340] {
            for size in [DynamicTypeSize.large, .xxLarge] {
                func height(_ title: String, _ excerpt: String) -> CGFloat {
                    let preview = ArticlePreview(title: title, excerpt: excerpt, read: false)
                        .dynamicTypeSize(size)
                    return UIHostingController(rootView: preview)
                        .sizeThatFits(in: CGSize(width: width, height: 1000)).height
                }
                let longTitle = String(repeating: "沿着河岸散步 A walk along the shore ", count: 5)
                let longBody = String(repeating: "The first ferry leaves at dawn. 清晨，第一班轮渡出发了。", count: 5)
                let single = height("First Light", "清晨")
                XCTAssertGreaterThan(height("First Light", longBody), single)
                let wrapped = height(longTitle, "清晨")
                XCTAssertGreaterThan(wrapped, single)
                XCTAssertEqual(height(longTitle, longBody), wrapped, accuracy: 1)
            }
        }
    }

    private final class PictureEngine: EddyEngine, @unchecked Sendable {
        override func image(url: String, page: String?) async throws -> ImageData {
            await MainActor.run {
                let rect = CGRect(x: 0, y: 0, width: 32, height: 48)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let png = UIGraphicsImageRenderer(bounds: rect, format: format).pngData { context in
                    UIColor.green.setFill()
                    context.fill(rect)
                }
                return ImageData(bytes: png, mime: "image/png")
            }
        }
    }

    private final class DelayedImages: EddyEngine, @unchecked Sendable {
        @MainActor var response: ImageData?
        @MainActor var requests: [String] = []
        @MainActor var active = 0
        @MainActor var peak = 0

        override func image(url: String, page: String?) async throws -> ImageData {
            try await load(url: url, page: page)
        }

        @MainActor private func load(url: String, page: String?) async throws -> ImageData {
            requests.append("\(url):\(page ?? "")")
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            try await Task.sleep(for: .milliseconds(30))
            return try XCTUnwrap(response)
        }
    }

    @MainActor
    func testMobileImagesBoundWorkAndShareFetchAcrossCancellation() async throws {
        let engine = DelayedImages(noHandle: .init())
        engine.response = try await PictureEngine(noHandle: .init()).image(url: "sample", page: nil)
        let cache = MobileImageCache()
        let loads = ["a", "a", "b", "c", "d", "e", "f"].map { url in
            Task { await cache.picture(engine: engine, url: url, page: "article", pixels: 24) }
        }
        for _ in 0..<100 where engine.active < 3 { try await Task.sleep(for: .milliseconds(1)) }
        loads[0].cancel()
        loads[6].cancel()
        var results: [MobileImageCache.Picture?] = []
        for load in loads { results.append(await load.value) }
        XCTAssertNil(results[0])
        XCTAssertNil(results[6])
        XCTAssertEqual(results.compactMap { $0 }.count, 5)
        XCTAssertEqual(engine.peak, 3)
        XCTAssertEqual(engine.requests.sorted(), ["a:article", "b:article", "c:article", "d:article", "e:article"])
        let cached = await cache.picture(engine: engine, url: "a", page: "article", pixels: 24)
        XCTAssertTrue(cached === results[1])
        XCTAssertEqual(cached?.image.size, CGSize(width: 16, height: 24))
        XCTAssertEqual(cached?.naturalSize, CGSize(width: 32, height: 48))
        XCTAssertEqual(engine.requests.count, 5)
    }

    @MainActor
    private func animatedGIF() throws -> ImageData {
        let bytes = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "com.compuserve.gif" as CFString, 2, nil))
        let rect = CGRect(x: 0, y: 0, width: 10, height: 10)
        for (color, delay) in [(UIColor.red, 0.08), (.blue, 0.23)] {
            let frame = UIGraphicsImageRenderer(bounds: rect).image { context in
                color.setFill()
                context.fill(rect)
            }
            let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
            CGImageDestinationAddImage(writer, try XCTUnwrap(frame.cgImage), properties as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return ImageData(bytes: bytes as Data, mime: "image/gif")
    }

    @MainActor
    func testOnlyFullscreenImageDecodesGIFWithVariableFrameDelays() async throws {
        let engine = DelayedImages(noHandle: .init())
        engine.response = try animatedGIF()
        let cache = MobileImageCache()
        let still = await cache.picture(engine: engine, url: "gif", page: "story", pixels: 48)
        XCTAssertNotNil(still?.image)
        XCTAssertNil(still?.animation)
        let full = await cache.picture(engine: engine, url: "gif", page: "story", pixels: 48, animate: true)
        let frames = try XCTUnwrap(full?.animation)
        let second = await frames.next(after: 0)
        let first = await frames.next(after: 1)
        XCTAssertEqual(second?.index, 1)
        XCTAssertEqual(second?.delay ?? 0, 0.08, accuracy: 0.001)
        XCTAssertEqual(first?.index, 0)
        XCTAssertEqual(first?.delay ?? 0, 0.23, accuracy: 0.001)
        XCTAssertEqual(engine.requests, ["gif:story", "gif:story"])
    }

    @MainActor
    func testGalleryZoomYieldsPansAtRestAndStopsGIFOffPage() async throws {
        let engine = DelayedImages(noHandle: .init())
        engine.response = try animatedGIF()
        let result = await MobileImageCache().picture(engine: engine, url: "gif", page: nil, pixels: 2560, animate: true)
        let picture = try XCTUnwrap(result)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        let view = GalleryZoom.Surface()
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 500)
        host.view.addSubview(view)
        view.show(picture, selected: true)
        view.layoutIfNeeded()
        XCTAssertEqual(view.minimumZoomScale, 1)
        XCTAssertEqual(view.maximumZoomScale, 5)
        XCTAssertEqual(view.photo.frame.size, CGSize(width: 300, height: 300))
        XCTAssertEqual(view.photo.frame.midY, view.bounds.midY, accuracy: 1)
        XCTAssertFalse(view.gestureRecognizerShouldBegin(view.panGestureRecognizer))
        view.setZoomScale(2, animated: false)
        XCTAssertEqual(view.photo.frame.width, 600, accuracy: 1)
        for _ in 0..<100 where view.photo.image === picture.image { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(view.photo.image)
        XCTAssertFalse(view.photo.image === picture.image)
        XCTAssertEqual(view.zoomScale, 2)
        view.show(picture, selected: false)
        XCTAssertEqual(view.zoomScale, 1)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(view.photo.image === picture.image)
    }

    @MainActor
    func testReaderDrawsPictureWithoutDeclaredDimensions() async throws {
        try await checkReaderDrawsPicture(declared: false)
    }

    @MainActor
    func testReaderDrawsKnownSizePictureWithoutEditingTextStorage() async throws {
        try await checkReaderDrawsPicture(declared: true)
    }

    @MainActor
    func testSimultaneousImageCorrectionsUseOneEditingTransaction() async throws {
        let engine = DelayedImages(noHandle: .init())
        engine.response = try await PictureEngine(noHandle: .init()).image(url: "icon", page: nil)
        let blocks = (0..<24).map { index in
            BlockView(id: "image\(index)", quoteDepth: 0, commentDepth: 0,
                      kind: .image(src: "icon", alt: "", width: nil, height: nil, caption: []))
        }
        let doc = DocumentView(contentHash: "icons", origin: .feed, format: .article, sourceUrl: nil, blocks: blocks, pages: [])
        let style = MobileTextStyle(typography: ReaderTypography(), language: .original, translationRevision: 0)
        let article = MobileArticleBuilder(engine: engine, item: readerItem, style: style, translation: nil,
                                           illustrations: MobileImageCache()).build(doc)
        let view = UITextView(usingTextLayoutManager: true)
        view.frame = CGRect(x: 0, y: 0, width: 360, height: 600)
        view.attributedText = article.text
        let manager = try XCTUnwrap(view.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        let edit = expectation(description: "Batch image bounds changes")
        let observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                               object: view.textStorage, queue: .main) { _ in edit.fulfill() }
        defer { NotificationCenter.default.removeObserver(observer) }
        // Drive all drawing callbacks together, including offscreen fragments.
        var pictures: [ReaderIllustration] = []
        for block in article.blocks {
            let index = block.range.location
            let picture = try XCTUnwrap(article.text.attribute(.attachment, at: index, effectiveRange: nil) as? ReaderIllustration)
            let location = try XCTUnwrap(manager.location(manager.documentRange.location, offsetBy: index))
            _ = picture.image(for: .zero, attributes: [:], location: location, textContainer: view.textContainer)
            pictures.append(picture)
        }
        await fulfillment(of: [edit], timeout: 2)
        XCTAssertEqual(engine.requests.count, 1)
        XCTAssertTrue(pictures.allSatisfy { $0.ratio == 1.5 })
    }

    @MainActor
    private func checkReaderDrawsPicture(declared: Bool) async throws {
        let engine = PictureEngine(noHandle: .init())
        defer { withExtendedLifetime(engine) {} }
        let attachment = ReaderIllustration(engine: engine, cache: MobileImageCache(),
                                            source: "https://example.invalid/sample.png", page: nil, label: "Sample",
                                            width: declared ? 32 : nil, height: declared ? 48 : nil)
        let view = UITextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.frame = CGRect(x: 0, y: 0, width: 160, height: 320)
        view.attributedText = NSAttributedString(attachment: attachment)
        let observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification,
                                                               object: view.textStorage, queue: .main) { _ in
            if declared { XCTFail("An unchanged image size must only invalidate rendering") }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        // Probe a pixel in the text view. Reserved space alone does not mean
        // that UIKit has asked the attachment to draw its bitmap.
        func renderedGreen() throws -> Bool {
            view.layoutIfNeeded()
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: -20, y: -30)
            view.layer.render(in: context)
            let pixel = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
            return pixel[0] < 40 && pixel[1] > 200 && pixel[2] < 40
        }

        for _ in 0..<100 {
            if try renderedGreen() { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(try renderedGreen())
        XCTAssertEqual(attachment.ratio, 1.5, accuracy: 0.01)
        XCTAssertLessThan(view.contentSize.height, 80)
        XCTAssertGreaterThanOrEqual(view.contentSize.height, 48)
    }

    @MainActor
    func testArticlePostersReuseBadgesWithoutChangingTheOriginalImage() async throws {
        let engine = PictureEngine(noHandle: .init())
        let cache = MobileImageCache()
        let updates = IllustrationUpdates()
        let original = await cache.image(engine: engine, url: "poster", pixels: 64)
        let photo = try XCTUnwrap(original)
        func rendered(_ kind: MediaKindView) async throws -> UIImage {
            let attachment = ReaderIllustration(engine: engine, cache: cache, source: "poster", page: nil, label: "",
                                                width: 32, height: 48, displayScale: 2, mediaSource: "clip",
                                                mediaKind: kind, updates: updates)
            let view = UITextView(usingTextLayoutManager: true)
            view.frame = CGRect(x: 0, y: 0, width: 160, height: 200)
            view.attributedText = NSAttributedString(attachment: attachment)
            let manager = try XCTUnwrap(view.textLayoutManager)
            manager.ensureLayout(for: manager.documentRange)
            var poster: UIImage?
            for _ in 0..<100 where poster == nil {
                poster = attachment.image(for: CGRect(origin: .zero, size: photo.size), attributes: [:],
                                          location: manager.documentRange.location, textContainer: view.textContainer)
                if poster == nil { try await Task.sleep(for: .milliseconds(10)) }
            }
            return try XCTUnwrap(poster)
        }
        let video = try await rendered(.video)
        let repeated = try await rendered(.video)
        let audio = try await rendered(.audio)
        XCTAssertTrue(video === repeated)
        XCTAssertNotEqual(video.pngData(), photo.pngData())
        XCTAssertNotEqual(video.pngData(), audio.pngData())
        let cached = await cache.image(engine: engine, url: "poster", pixels: 64)
        XCTAssertTrue(cached === photo)
    }

    @MainActor
    func testReaderCapsBlockImagesAtNaturalDimensions() throws {
        let view = UITextView(usingTextLayoutManager: true)
        let location = try XCTUnwrap(view.textLayoutManager?.documentRange.location)
        func size(_ width: UInt32, _ height: UInt32) -> CGSize {
            let attachment = ReaderIllustration(engine: PictureEngine(noHandle: .init()), cache: MobileImageCache(),
                                                source: "image", page: nil, label: "", width: width, height: height)
            return attachment.attachmentBounds(for: [:], location: location, textContainer: view.textContainer,
                                               proposedLineFragment: CGRect(x: 0, y: 0, width: 360, height: 1024),
                                               position: .zero).size
        }
        XCTAssertEqual(size(72, 72), CGSize(width: 72, height: 72))
        XCTAssertEqual(size(36, 36), CGSize(width: 36, height: 36))
        XCTAssertEqual(size(1200, 800), CGSize(width: 360, height: 240))
    }

    @MainActor
    func testArticleGalleryIncludesTablePhotosInOrderAndSkipsSmiliesAndPosters() throws {
        let smile = RunView(text: ":)", style: 0, link: nil, math: false, image: "emoji")
        let caption = RunView(text: "Coast", style: 0, link: nil, math: false, image: nil)
        let rows = ["a", "b"].map { name in
            let photo = TableImageView(src: "same-url", alt: name, width: nil, height: nil)
            return TableRowView(cells: [TableCellView(header: false, colspan: 1, rowspan: 1, runs: [], images: [photo])])
        }
        let blocks = [
            BlockView(id: "p", quoteDepth: 0, commentDepth: 0, kind: .paragraph(runs: [smile])),
            BlockView(id: "first", quoteDepth: 0, commentDepth: 0,
                      kind: .image(src: "a", alt: "Sea", width: 72, height: 72, caption: [caption])),
            BlockView(id: "t", quoteDepth: 0, commentDepth: 0, kind: .table(rows: rows)),
            BlockView(id: "movie", quoteDepth: 0, commentDepth: 0,
                      kind: .media(media: .video, src: "movie", poster: "poster", title: nil)),
            BlockView(id: "last", quoteDepth: 0, commentDepth: 0,
                      kind: .image(src: "b", alt: "Sky", width: nil, height: nil, caption: []))
        ]
        let doc = DocumentView(contentHash: "f", origin: .feed, format: .article, sourceUrl: nil, blocks: blocks, pages: [])
        let style = MobileTextStyle(typography: ReaderTypography(), language: .original, translationRevision: 0)
        let article = MobileArticleBuilder(engine: PictureEngine(noHandle: .init()), item: readerItem, style: style,
                                           translation: nil, illustrations: MobileImageCache()).build(doc)
        XCTAssertTrue(article.hasTables)
        XCTAssertEqual(article.images.map(\.src), ["a", "same-url", "same-url", "b"])
        XCTAssertEqual(article.images.map(\.alt), ["Sea", "a", "b", "Sky"])
        XCTAssertEqual(article.images.map(\.caption), ["Coast", nil, nil, nil])
        XCTAssertEqual(Set(article.images.map(\.id)).count, 4)
        let attachments = article.blocks.map { article.text.attribute(.attachment, at: $0.range.location, effectiveRange: nil) }
        XCTAssertEqual(attachments.map { ($0 as? ReaderIllustration)?.imageIndex }, [nil, 0, nil, nil, 3])
        XCTAssertEqual((attachments[2] as? ReaderTable)?.firstImage, 1)
    }

    private final class Tap: UITapGestureRecognizer {
        var point = CGPoint.zero
        override func location(in view: UIView?) -> CGPoint { view == nil ? .zero : point }
    }

    @MainActor
    func testArticleTapUsesCenteredImageBoundsAndPageURL() throws {
        let engine = PictureEngine(noHandle: .init())
        let doc = DocumentView(contentHash: "image", origin: .feed, format: .article, sourceUrl: nil, blocks: [
            BlockView(id: "photo", quoteDepth: 0, commentDepth: 0,
                      kind: .image(src: "image", alt: "", width: 32, height: 48, caption: []))
        ], pages: [])
        let style = MobileTextStyle(typography: ReaderTypography(), language: .original, translationRevision: 0)
        let article = MobileArticleBuilder(engine: engine, item: readerItem, style: style, translation: nil,
                                           illustrations: MobileImageCache()).build(doc)
        XCTAssertFalse(article.hasTables)
        let session = ReadingSession(engine: engine, item: readerItem, changed: {})
        let inset = UIEdgeInsets(top: 100, left: 20, bottom: 50, right: 20)
        var gallery: ArticleImageGallery?
        var chromeTaps = 0
        let owner = ArticleTextView(session: session, item: readerItem, document: doc, style: style, target: nil,
                                    visible: true, trackpad: false, width: 360, insets: inset, previous: nil, next: nil,
                                    navigate: { _ in }, onTap: { chromeTaps += 1 }, onScroll: { _ in },
                                    onPositioned: { _ in }, onOpenImage: { gallery = $0 })
        let coordinator = owner.makeCoordinator()
        let view = ArticleTextView.ReaderTextView(usingTextLayoutManager: true)
        coordinator.article = article
        coordinator.textView = view
        view.frame = CGRect(x: 0, y: 0, width: 360, height: 600)
        view.isEditable = false
        view.textContainerInset = inset
        view.attributedText = article.text
        view.layoutIfNeeded()
        let manager = try XCTUnwrap(view.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        let location = try XCTUnwrap(manager.location(manager.documentRange.location, offsetBy: article.blocks[0].range.location))
        let fragment = try XCTUnwrap(manager.textLayoutFragment(for: location))
        let tap = Tap()
        tap.point = CGPoint(x: 180, y: fragment.layoutFragmentFrame.midY + inset.top)
        coordinator.tap(tap)
        XCTAssertEqual(gallery?.images, article.images)
        XCTAssertEqual(gallery?.initialIndex, 0)
        XCTAssertEqual(gallery?.pageURL, readerItem.url)
        XCTAssertEqual(chromeTaps, 0)
        tap.point.x = 60
        coordinator.tap(tap)
        XCTAssertEqual(chromeTaps, 1)
    }

    @MainActor
    func testArticleTapOpensMediaPosterAndHandlesImageHitFallback() throws {
        let engine = PictureEngine(noHandle: .init())
        let clip = try XCTUnwrap(URL(string: "http://192.168.1.5:8789/media/clip.MP4?token=sample"))
        let doc = DocumentView(contentHash: "motion", origin: .feed, format: .article, sourceUrl: nil, blocks: [
            BlockView(id: "clip", quoteDepth: 0, commentDepth: 0,
                      kind: .media(media: .video, src: clip.absoluteString, poster: "poster", title: nil)),
            BlockView(id: "photo", quoteDepth: 0, commentDepth: 0,
                      kind: .image(src: "photo", alt: "Sea", width: 32, height: 48, caption: []))
        ], pages: [])
        let style = MobileTextStyle(typography: ReaderTypography(), language: .original, translationRevision: 0)
        let article = MobileArticleBuilder(engine: engine, item: readerItem, style: style, translation: nil,
                                           illustrations: MobileImageCache()).build(doc)
        let session = ReadingSession(engine: engine, item: readerItem, changed: {})
        let inset = UIEdgeInsets(top: 40, left: 20, bottom: 20, right: 20)
        var opened: URL?
        var gallery: ArticleImageGallery?
        var chromeTaps = 0
        let owner = ArticleTextView(session: session, item: readerItem, document: doc, style: style, target: nil,
                                    visible: true, trackpad: false, width: 360, insets: inset, previous: nil, next: nil,
                                    navigate: { _ in }, onTap: { chromeTaps += 1 }, onScroll: { _ in },
                                    onPositioned: { _ in }, onOpenImage: { gallery = $0 }, onOpenMedia: { opened = $0 })
        let coordinator = owner.makeCoordinator()
        let view = ArticleTextView.ReaderTextView(usingTextLayoutManager: true)
        coordinator.article = article
        coordinator.textView = view
        view.frame = CGRect(x: 0, y: 0, width: 360, height: 700)
        view.isEditable = false
        view.textContainerInset = inset
        view.attributedText = article.text
        view.layoutIfNeeded()
        let manager = try XCTUnwrap(view.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        let tap = Tap()
        func frame(_ index: Int) throws -> CGRect {
            let offset = article.blocks[index].range.location
            let location = try XCTUnwrap(manager.location(manager.documentRange.location, offsetBy: offset))
            return try XCTUnwrap(manager.textLayoutFragment(for: location)).layoutFragmentFrame
        }
        tap.point = CGPoint(x: 180, y: try frame(0).midY + inset.top)
        coordinator.tap(tap)
        XCTAssertEqual(opened, clip)
        XCTAssertNil(gallery)
        XCTAssertNil(session.browser)
        coordinator.owner.onOpenMedia = nil
        coordinator.tap(tap)
        XCTAssertEqual(session.browser?.url, clip)

        let photo = try frame(1)
        let fallback = ArticleTextView.Coordinator.hitRect(.zero, in: photo, measured: CGSize(width: 32, height: 48))
        XCTAssertEqual(fallback.midX, photo.midX, accuracy: 0.1)
        XCTAssertEqual(fallback.midY, photo.midY, accuracy: 0.1)
        XCTAssertEqual(fallback.width, 32)
        XCTAssertEqual(ArticleTextView.Coordinator.hitRect(.zero, in: photo, measured: .zero), photo)
        tap.point.y = fallback.midY + inset.top
        coordinator.tap(tap)
        XCTAssertEqual(gallery?.images.map(\.src), ["photo"])
        XCTAssertEqual(chromeTaps, 0)
        XCTAssertTrue(isDirectPlayableMedia(clip))
        for suffix in ["mp4", "m4v", "mov", "webm", "m3u8", "mp3", "m4a", "aac", "wav", "ogg", "flac"] {
            XCTAssertTrue(isDirectPlayableMedia(try XCTUnwrap(URL(string: "https://example.invalid/audio.\(suffix)"))))
        }
        for link in ["https://example.invalid/a.html?clip=b.mp4", "file:///a.mp4", "ftp://example.invalid/b.mp3"] {
            XCTAssertFalse(isDirectPlayableMedia(try XCTUnwrap(URL(string: link))))
        }
    }

    @MainActor
    func testArticleViewerStartsAtSelectedPhotoAndZooms() async throws {
        let gallery = ArticleImageGallery(images: [
            ArticleImageItem(id: "a", src: "a", alt: "Sea", caption: nil),
            ArticleImageItem(id: "b", src: "b", alt: "Sky", caption: "A cloud")
        ], initialIndex: 1, pageURL: readerItem.url)
        let viewer = ArticleImageViewer(engine: PictureEngine(noHandle: .init()), gallery: gallery)
        let host = UIHostingController(rootView: viewer)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func selectedPhoto(in view: UIView) -> UIImageView? {
            if let photo = view as? UIImageView, photo.image != nil, photo.accessibilityLabel == "Sky",
               window.bounds.contains(photo.convert(CGPoint(x: photo.bounds.midX, y: photo.bounds.midY), to: window)) {
                return photo
            }
            for child in view.subviews {
                if let photo = selectedPhoto(in: child) { return photo }
            }
            return nil
        }
        for _ in 0..<100 where selectedPhoto(in: host.view) == nil { try await Task.sleep(for: .milliseconds(20)) }
        let image = try XCTUnwrap(selectedPhoto(in: host.view))
        let scroll = try XCTUnwrap(image.superview as? UIScrollView)
        // A decoded frame can arrive just before its first layout pass.
        scroll.layoutIfNeeded()
        XCTAssertEqual(scroll.minimumZoomScale, 1)
        XCTAssertEqual(scroll.maximumZoomScale, 5)
        XCTAssertEqual(image.frame.midX, scroll.bounds.midX, accuracy: 1)
        XCTAssertEqual(image.frame.midY, scroll.bounds.midY, accuracy: 1)
        let width = image.frame.width
        XCTAssertGreaterThan(width, 0)
        scroll.setZoomScale(2.5, animated: false)
        XCTAssertEqual(image.frame.width, width * 2.5, accuracy: 1)
    }

    @MainActor
    func testGalleryAndPanesCancelShortOrReversedSwipes() {
        for direction in [CGFloat(1), -1] {
            XCTAssertFalse(PaneSwipe.commits(distance: 34 * direction, velocity: 700 * direction))
            XCTAssertFalse(PaneSwipe.commits(distance: 120 * direction, velocity: -200 * direction))
            XCTAssertTrue(PaneSwipe.commits(distance: 60 * direction, velocity: 700 * direction))
            XCTAssertTrue(PaneSwipe.commits(distance: 100 * direction, velocity: 0))
        }
    }

    func testGalleryReturnsToCurrentTileAcrossWindowAndSafeAreaOffsets() {
        let window = CGRect(x: 53, y: 64, width: 400, height: 760)
        let photo = CGRect(x: 93, y: 224, width: 320, height: 400)
        let tile = CGRect(x: 270, y: 120, width: 128, height: 160)
        let motion = GalleryMotion(viewport: window, media: photo, drag: 140, landing: tile)
        XCTAssertEqual(photo.width * motion.scale, tile.width, accuracy: 0.01)
        XCTAssertEqual(photo.height * motion.scale, tile.height, accuracy: 0.01)
        let x = window.midX + (photo.midX - window.midX) * motion.scale + motion.offset.width
        let y = window.midY + (photo.midY - window.midY) * motion.scale + motion.offset.height
        XCTAssertEqual(x, tile.midX, accuracy: 0.01)
        XCTAssertEqual(y, tile.midY, accuracy: 0.01)
    }

    func testGalleryCropsLandscapePhotoToPortraitCoverWithoutStretching() {
        let window = CGRect(x: 0, y: 60, width: 400, height: 760)
        let photo = CGRect(x: 0, y: 320, width: 400, height: 240)
        let tile = CGRect(x: 10, y: 120, width: 80, height: 120)
        let motion = GalleryMotion(viewport: window, media: photo, drag: 160, landing: tile)
        let visible = photo.insetBy(dx: motion.crop.x, dy: motion.crop.y)
        XCTAssertEqual(visible.width * motion.scale, tile.width, accuracy: 0.01)
        XCTAssertEqual(visible.height * motion.scale, tile.height, accuracy: 0.01)
        XCTAssertEqual(motion.crop.radius * motion.scale, GalleryRow.cornerRadius, accuracy: 0.01)
    }

    func testGallerySwipeTracksDistanceAndResetsWithoutATarget() {
        let frame = CGRect(x: 0, y: 62, width: 402, height: 780)
        func motion(_ drag: CGFloat, _ tile: CGRect? = nil) -> GalleryMotion {
            GalleryMotion(viewport: frame, media: frame, drag: drag, landing: tile)
        }
        XCTAssertEqual(motion(0).scale, 1)
        XCTAssertEqual(motion(0).offset, .zero)
        XCTAssertLessThan(motion(140).scale, motion(34).scale)
        XCTAssertGreaterThan(motion(140).offset.width, motion(34).offset.width)
        XCTAssertEqual(motion(800).progress, 1)
        let offscreen = CGRect(x: 10, y: 1000, width: 160, height: 180)
        XCTAssertEqual(motion(140, offscreen).offset, motion(140).offset)
        XCTAssertEqual(motion(140, .zero).scale, motion(140).scale)
    }

    func testPullProgressTracksBothEdgesAndReversesBeforeRelease() throws {
        func pull(_ y: CGFloat) -> ReadingPull? {
            ReadingPull(offset: y, limit: 450, previousID: "before", nextID: "after")
        }
        XCTAssertNil(pull(-24))
        XCTAssertNil(pull(225))
        XCTAssertNil(pull(470))
        let halfway = try XCTUnwrap(pull(506))
        XCTAssertTrue(halfway.next)
        XCTAssertEqual(halfway.targetID, "after")
        XCTAssertEqual(halfway.progress, 0.5)
        XCTAssertFalse(halfway.armed)
        XCTAssertEqual(pull(542)?.armed, true)
        XCTAssertEqual(pull(620)?.progress, 1)
        XCTAssertEqual(pull(530)?.armed, false)
        let previous = try XCTUnwrap(pull(-60))
        XCTAssertFalse(previous.next)
        XCTAssertEqual(previous.targetID, "before")
        XCTAssertEqual(previous.progress, 0.5)
        XCTAssertEqual(pull(-96)?.armed, true)
        XCTAssertEqual(pull(-95)?.armed, false)
    }

    func testShortDocumentCanTurnButCannotGoPastItsBoundaries() throws {
        for direction in [CGFloat(-1), 1] {
            let start = try XCTUnwrap(ReadingPull(offset: 56 * direction, limit: 0, previousID: nil, nextID: nil))
            XCTAssertTrue(start.progress > 0 && start.progress < 1)
            XCTAssertFalse(start.reachedThreshold)
            let edge = try XCTUnwrap(ReadingPull(offset: 200 * direction, limit: 0, previousID: nil, nextID: nil))
            XCTAssertEqual(edge.next, direction > 0)
            XCTAssertNil(edge.targetID)
            XCTAssertEqual(edge.progress, 1)
            XCTAssertTrue(edge.reachedThreshold)
            XCTAssertFalse(edge.armed)
        }
        let turn = try XCTUnwrap(ReadingPull(offset: 100, limit: 0, previousID: nil, nextID: "chapter-2"))
        XCTAssertTrue(turn.armed)
    }

    @MainActor
    private func temporaryLibrary() throws -> (URL, () throws -> EddyEngine) {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let data = root.appendingPathComponent("library")
        let service = "dev.eddy.MobileTests.\(id)"
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        addTeardownBlock {
            KeychainPlatform(service: service).secretClear()
            try? FileManager.default.removeItem(at: root)
        }

        func open() throws -> EddyEngine {
            try EddyEngine(dataDir: data.path, platform: KeychainPlatform(service: service),
                           defaultCacheLimit: 64 * 1024 * 1024)
        }
        return (root, open)
    }

    @MainActor
    private func pdfFixture(pages: Int = 4) throws -> (URL, () throws -> EddyEngine) {
        let (root, open) = try temporaryLibrary()
        let file = root.appendingPathComponent("Field Notes.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 320, height: 480))
        try renderer.writePDF(to: file) { context in
            for page in 1...pages {
                context.beginPage()
                ("Field notes, page \(page)" as NSString).draw(at: CGPoint(x: 24, y: 36),
                                                              withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }

        return (file, open)
    }

    @MainActor
    func testSavedWebShelfBuildsReadingSequenceAndListBoundaries() async throws {
        let (_, open) = try temporaryLibrary()
        let engine = try open()
        for title in ["North", "East", "West"] {
            _ = try await engine.saveSelection(body: "\(title) shore", sourceUrl: "https://example.invalid/\(title)")
        }
        let entries = try engine.collection().sorted { $0.title < $1.title }
        let shelf = MobileVolume.all(sources: [], entries: entries, stats: [:])
        XCTAssertEqual(shelf.count, 3)
        let first = try XCTUnwrap(shelf.first)
        let second = try XCTUnwrap(shelf.dropFirst().first)
        let reading = try XCTUnwrap(MobileReading.open(second, in: shelf, current: first.id, engine: engine))
        XCTAssertEqual(reading.item.id, second.id)
        XCTAssertEqual(reading.contents.map(\.id), shelf.map(\.id))
        XCTAssertEqual(reading.boundary(next: true), "End of list")
        XCTAssertEqual(reading.boundary(next: false), "Start of list")
        let single = try XCTUnwrap(MobileReading.open(second, in: [second], current: first.id, engine: engine))
        XCTAssertEqual(single.boundary(next: true), "End of article")
        XCTAssertEqual(single.boundary(next: false), "Start of article")
        let missing = try XCTUnwrap(MobileReading.open(second, in: [first], current: first.id, engine: engine))
        XCTAssertEqual(missing.item.id, second.id)
        XCTAssertEqual(missing.contents.map(\.id), [first.id, second.id])
    }

    private final class MediaEngine: ReaderEngine, @unchecked Sendable {
        var documents = 0
        var forces: [Bool] = []
        var mediaStatus = MediaStatusView.ready

        override func document(itemId: String) async throws -> DocumentView? {
            documents += 1
            return nil
        }

        override func resolveMedia(itemId: String, force: Bool) async throws -> MediaSetView {
            forces.append(force)
            let entry = MediaItemView(kind: itemId.hasSuffix(".mp4") ? .video : .image,
                                      src: "https://example.invalid/\(itemId)", poster: nil,
                                      width: nil, height: nil, duration: nil, hasAudio: false, provider: nil)
            return MediaSetView(status: mediaStatus, items: mediaStatus == .ready ? [entry] : [], thumbnail: nil)
        }

        override func markRead(itemIds: [String]) throws {
            XCTAssertFalse(Thread.isMainThread)
            readWrites += 1
        }
    }

    private func savedItem(_ name: String) -> ItemView {
        ItemView(id: name, kind: .saved, format: .article, title: name, url: "https://example.invalid/\(name)",
                 author: nil, sourceId: nil, sourceTitle: nil, publishedAt: 0, readingState: .unread, read: false,
                 starred: false, progress: 0, finished: false, excerpt: nil, lang: nil, textLen: 0,
                 seriesId: nil, chapterIndex: nil, chapterLevel: 0, lastReadAt: nil)
    }

    @MainActor
    func testInlineMediaFitsStageAndOpensOnlyAlbumImages() async throws {
        let item = savedItem("mixed")
        func entry(_ kind: MediaTypeView, _ src: String) -> MediaItemView {
            MediaItemView(kind: kind, src: src, poster: nil, width: nil, height: nil, duration: nil,
                          hasAudio: false, provider: nil)
        }
        let album = MediaSetView(status: .ready, items: [
            entry(.image, "photo.png"), entry(.video, "clip.mp4"), entry(.image, "photo.png")
        ], thumbnail: nil)
        var gallery: ArticleImageGallery?
        let stage = MobileMediaView(engine: PictureEngine(noHandle: .init()), item: item, media: album,
                                    topInset: 48, bottomInset: 64, onReload: {}, onTapChrome: {}, onOpenImage: { gallery = $0 })
        stage.openImage(at: 1)
        XCTAssertNil(gallery)
        stage.openImage(at: 2)
        XCTAssertEqual(gallery?.images.map(\.src), ["photo.png", "photo.png"])
        XCTAssertEqual(gallery?.initialIndex, 1)
        XCTAssertEqual(gallery?.pageURL, item.url)
        XCTAssertNotEqual(gallery?.images.first?.id, gallery?.images.last?.id)

        let host = UIHostingController(rootView: stage)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func findPhoto(_ view: UIView) -> MediaFrameView? {
            if let photo = view as? MediaFrameView, photo.image != nil,
               photo.convert(photo.bounds, to: window).intersects(window.bounds) { return photo }
            for child in view.subviews {
                if let photo = findPhoto(child) { return photo }
            }
            return nil
        }
        for _ in 0..<100 where findPhoto(host.view) == nil { try await Task.sleep(for: .milliseconds(20)) }
        let photo = try XCTUnwrap(findPhoto(host.view))
        let frame = photo.convert(photo.bounds, to: window)
        XCTAssertGreaterThan(frame.width, 100)
        XCTAssertGreaterThanOrEqual(frame.minY, 48)
        XCTAssertLessThanOrEqual(frame.maxY, window.bounds.height - 64)
    }

    @MainActor
    func testReadingSessionOpensSavedMediaItem() async throws {
        for name in ["photo.png", "anim.gif", "clip.mp4", "album"] {
            let engine = MediaEngine(noHandle: .init())
            var changes = 0
            let session = ReadingSession(engine: engine, item: savedItem(name)) { changes += 1 }
            await session.open()
            XCTAssertEqual(engine.documents, name == "album" ? 1 : 0)
            XCTAssertEqual(engine.ruleRuns, 0)
            XCTAssertEqual(session.mediaSet?.items.first?.kind, name == "clip.mp4" ? .video : .image)
            XCTAssertTrue(session.isMedia)
            XCTAssertTrue(session.hasMedia)
            XCTAssertFalse(session.resolvingMedia)
            XCTAssertFalse(session.loading)
            XCTAssertNil(session.failure)
            XCTAssertTrue(session.finished)
            XCTAssertEqual(session.progress, 1)
            XCTAssertEqual(changes, 1)
            await session.open()
            XCTAssertEqual(engine.forces, [false])
            await session.reloadMedia()
            XCTAssertEqual(engine.forces, [false, true])
            XCTAssertEqual(engine.readWrites, 1)
            session.close()
        }
    }

    @MainActor
    func testUnavailableMediaOnlyMarksReadAfterSuccessfulRetry() async {
        let engine = MediaEngine(noHandle: .init())
        engine.mediaStatus = .needsSignIn
        let session = ReadingSession(engine: engine, item: savedItem("clip.mp4"), changed: {})
        await session.open()
        XCTAssertEqual(session.mediaSet?.status, .needsSignIn)
        XCTAssertFalse(session.hasMedia)
        XCTAssertFalse(session.finished)
        XCTAssertEqual(engine.readWrites, 0)
        engine.mediaStatus = .ready
        await session.reloadMedia()
        XCTAssertEqual(engine.forces, [false, true])
        XCTAssertTrue(session.hasMedia)
        XCTAssertEqual(engine.readWrites, 1)
        session.close()

        engine.mediaStatus = .noMedia
        let empty = ReadingSession(engine: engine, item: savedItem("empty"), changed: {})
        await empty.open()
        XCTAssertFalse(empty.isMedia)
        XCTAssertEqual(empty.failure, "This item has no readable content on this device yet.")
        XCTAssertEqual(engine.readWrites, 1)
        empty.close()
    }

    @MainActor
    func testReadingFilterKeepsFinishedItemsOnlyForTheCurrentVisit() async throws {
        let (file, open) = try pdfFixture()
        let engine = try open()
        let id = try await engine.importFile(path: file.path).itemId
        func results(_ state: ReadingState, keep: [String] = []) throws -> [String] {
            let query = ItemQueryView(filter: .all, unreadOnly: false, readingState: state, keep: keep, limit: 20, offset: 0)
            return try engine.items(query: query).map(\.id)
        }
        XCTAssertEqual(try results(.unread), [id])
        _ = try engine.recordPageProgress(itemId: id, page: 1, pageCount: 4, force: true)
        XCTAssertTrue(try results(.unread).isEmpty)
        XCTAssertEqual(try results(.reading), [id])
        try engine.markRead(itemIds: [id])
        XCTAssertTrue(try results(.reading).isEmpty)
        XCTAssertEqual(try results(.reading, keep: [id]), [id])
        XCTAssertEqual(try results(.read), [id])
        try engine.markUnread(itemIds: [id])
        XCTAssertEqual(try results(.unread), [id])
    }

    @MainActor
    func testSinglePagePDFCompletesAndCanBeReset() async throws {
        let (file, open) = try pdfFixture(pages: 1)
        let engine = try open()
        let id = try await engine.importFile(path: file.path).itemId
        let reader = ReadingSession(engine: engine, item: try XCTUnwrap(engine.item(id: id)), changed: {})
        await reader.open()
        await reader.writing?.value
        XCTAssertTrue(reader.finished)
        XCTAssertEqual(try engine.item(id: id)?.readingState, .read)
        let reset = await reader.markUnread()
        XCTAssertTrue(reset)
        reader.close()
        XCTAssertEqual(try engine.item(id: id)?.readingState, .unread)
        XCTAssertEqual(try engine.item(id: id)?.progress, 0)
    }

    @MainActor
    func testPDFStarAndReadingPositionSurviveReopening() async throws {
        let (file, open) = try pdfFixture()
        let itemID = try await importAndRead(file, using: open())
        try FileManager.default.removeItem(at: file)
        let reopened = try open()
        let saved = try XCTUnwrap(reopened.item(id: itemID))
        XCTAssertTrue(saved.starred)
        XCTAssertEqual(saved.progress, 0.25, accuracy: 0.0001)
        let reader = ReadingSession(engine: reopened, item: saved, changed: {})
        await reader.open()
        XCTAssertTrue(reader.showsPDF)
        XCTAssertEqual(reader.page, 1)
        reader.close()
    }

    @MainActor
    func testMarkReadFinishesAnOpenedPDFWithoutLosingItsPendingPage() async throws {
        let (file, open) = try pdfFixture()
        let itemID: String
        do {
            let engine = try open()
            itemID = try await engine.importFile(path: file.path).itemId
            let item = try XCTUnwrap(engine.item(id: itemID))
            let reader = ReadingSession(engine: engine, item: item, changed: {})
            await reader.open()
            let opened = try XCTUnwrap(engine.item(id: itemID))
            XCTAssertEqual(opened.readingState, .unread)
            XCTAssertFalse(opened.finished)

            reader.showPage(1)
            let success = await reader.markRead()
            XCTAssertTrue(success)
            reader.close()
            let afterClose = await reader.markRead()
            XCTAssertFalse(afterClose)
        }

        let reopened = try open()
        let saved = try XCTUnwrap(reopened.item(id: itemID))
        XCTAssertEqual(saved.readingState, .read)
        XCTAssertTrue(saved.finished)
        XCTAssertEqual(try reopened.resumePoint(itemId: itemID)?.page, 1)
    }

    // Release the first engine, its model and its reader before opening the library again.
    @MainActor
    private func importAndRead(_ file: URL, using engine: EddyEngine) async throws -> String {
        let imported = try await engine.importFile(path: file.path)
        XCTAssertFalse(imported.existing)
        let model = MobileModel(engine: engine)
        await model.reload()
        var panes = PaneBrowsing()
        panes.choose(.pdfs, sources: model.feeds)
        let row = try XCTUnwrap(panes.volumes(model.volumes, in: panes.scope).first)
        XCTAssertEqual(row.id, imported.itemId)
        XCTAssertEqual(row.entry?.kind, .pdf)

        let reading = try XCTUnwrap(MobileReading.open(row, current: nil, engine: engine))
        let reader = ReadingSession(engine: engine, item: reading.item, changed: {})
        await reader.open()
        XCTAssertEqual(reader.pdf?.pageCount, 4)
        await reader.toggleStar()
        reader.showPage(1)
        reader.close()
        await reader.writing?.value

        await model.reload()
        XCTAssertEqual(model.starredCount, 1)
        panes.switchMode(.library)
        let volume = try XCTUnwrap(panes.volumes(model.volumes, in: panes.scope).first)
        let book = try XCTUnwrap(MobileReading.open(volume, current: nil, engine: engine))
        XCTAssertEqual(book.item.id, imported.itemId)
        XCTAssertTrue(book.item.starred)
        XCTAssertTrue(volume.inProgress)
        XCTAssertEqual(try engine.resumePoint(itemId: imported.itemId)?.page, 1)
        return imported.itemId
    }

    func testContentSelectionDoesNotSwitchModes() {
        var panes = PaneBrowsing()
        panes.choose(.books, sources: [])
        XCTAssertEqual(panes.mode, .feeds)
        panes.switchMode(.library)
        XCTAssertEqual(panes.scope, .books)
        panes.choose(.subscriptions, sources: [])
        panes.openedPeriodical("journal")
        XCTAssertEqual(panes.mode, .library)

        panes.switchMode(.gallery)
        panes.choose(.media, sources: [])
        panes.switchMode(.feeds)
        XCTAssertEqual(panes.scope, .feed("journal"))
        panes.switchMode(.library)
        XCTAssertEqual(panes.scope, .subscriptions)
        panes.switchMode(.gallery)
        XCTAssertEqual(panes.scope.galleryScope, .saved)
    }

    func testFeedMapsToShelfWithoutReplacingGallerySelection() {
        let source = SourceView(id: "journal", saved: false, title: "Journal", category: "Design",
                                siteUrl: nil, unread: 3, fullText: .auto, sourceRule: nil,
                                truncated: false, gallery: false)
        var panes = PaneBrowsing()
        panes.choose(.feed(source.id), sources: [source])
        XCTAssertEqual(panes.mode, .feeds)
        panes.switchMode(.library)
        XCTAssertEqual(panes.scope, .folder("Design"))
        let volumes = MobileVolume.all(sources: [source], entries: [], stats: [:])
        XCTAssertEqual(panes.volumes(volumes, in: panes.scope).map(\.id), ["journal"])
        panes.switchMode(.gallery)
        panes.choose(.feed(source.id), sources: [source])
        panes.validateGallery(feeds: [source], folders: ["Design"])
        XCTAssertEqual(panes.gallery.galleryScope, .source(id: "journal"))
        panes.validateGallery(feeds: [source], folders: [])
        XCTAssertEqual(panes.gallery, .all)
        panes.switchMode(.feeds)
        XCTAssertEqual(panes.scope, .feed(source.id))
    }
}

extension MobileTests {
    private final class FeedIconEngine: EddyEngine, @unchecked Sendable {
        @MainActor private(set) var requests: [String: Int] = [:]

        override func feedIcon(sourceId: String) async throws -> ImageData? {
            await MainActor.run {
                requests[sourceId, default: 0] += 1
                if sourceId == "offline", requests[sourceId] == 1 { return nil }
                let png = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).pngData { context in
                    (sourceId == "black" ? UIColor.black : UIColor.white).setFill()
                    context.fill(CGRect(x: 8, y: 8, width: 16, height: 16))
                }
                return ImageData(bytes: png, mime: "image/png")
            }
        }
    }

    @MainActor
    func testFeedIconsShareRequestsAndRetryOnlyMisses() async throws {
        let engine = FeedIconEngine(noHandle: .init())
        let icons = MobileFeedIcons(engine: engine)
        async let sidebar = icons.icon(for: "black")
        async let article = icons.icon(for: "black")
        let (first, second) = await (sidebar, article)
        let black = try XCTUnwrap(first)
        XCTAssertTrue(black === second)
        XCTAssertEqual(black.ink, .dark)
        XCTAssertEqual(engine.requests["black"], 1)

        for _ in 0..<2 {
            let missing = await icons.icon(for: "offline")
            XCTAssertNil(missing)
        }
        XCTAssertEqual(engine.requests["offline"], 1)
        icons.retryMissing()
        XCTAssertEqual(icons.epoch, 1)
        let recovered = await icons.icon(for: "offline")
        XCTAssertEqual(recovered?.ink, .light)
        XCTAssertEqual(engine.requests["offline"], 2)
        XCTAssertTrue(icons.cached("black") === black)
        XCTAssertEqual(engine.requests["black"], 1)
    }
}

extension MobileTests {
    func testCollapsedSubscriptionFoldersRestoreIndependently() throws {
        let first = "Design, 文档"
        let second = "Books \"new\"\n2026"
        var folders = MobileFolderFolds()
        XCTAssertTrue(folders.collapsed.isEmpty)
        folders.toggle(first)
        folders.toggle(second)
        var restored = try XCTUnwrap(MobileFolderFolds(rawValue: folders.rawValue))
        XCTAssertEqual(restored.collapsed, [first, second])
        restored.toggle(first)
        XCTAssertEqual(MobileFolderFolds(rawValue: restored.rawValue)?.collapsed, [second])
        XCTAssertNil(MobileFolderFolds(rawValue: "invalid"))
    }

    @MainActor
    func testSubscriptionFullTextOverrideReplacesAndRestoresRules() async throws {
        let id = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let platform = KeychainPlatform(service: "dev.eddy.MobileTests.\(id)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            platform.secretClear()
            try? FileManager.default.removeItem(at: directory)
        }
        let engine = try EddyEngine(dataDir: directory.path, platform: platform, defaultCacheLimit: 64 * 1024 * 1024)
        let otherRules = [FullTextRuleView(scope: .source(id: "other"), mode: .always),
                          FullTextRuleView(scope: .category(name: "Design"), mode: .never),
                          FullTextRuleView(scope: .all, mode: .auto)]
        try engine.setFullTextRules(rules: otherRules)
        let model = MobileModel(engine: engine)
        var override: FullTextModeView?
        for mode: FullTextModeView? in [.always, .auto, .never, nil] {
            let feed = SourceView(id: "journal", saved: false, title: "Journal", category: "Design",
                                  siteUrl: nil, unread: 2, fullText: override ?? .never, sourceRule: override,
                                  truncated: false, gallery: false)
            await model.setFullText(source: feed, mode)
            XCTAssertNil(model.message)
            let ownRule = mode.map { [FullTextRuleView(scope: .source(id: feed.id), mode: $0)] } ?? []
            XCTAssertEqual(try engine.fullTextRules(), ownRule + otherRules)
            override = mode
        }
    }
}

extension MobileTests {
    @MainActor
    func testChineseFacesAndLicensesAreBundled() throws {
        for (file, owner) in [("OFL", "LXGW"), ("SourceHanSerif-OFL", "Adobe")] {
            let license = try XCTUnwrap(Bundle.main.url(forResource: file, withExtension: "txt"))
            let text = try String(contentsOf: license, encoding: .utf8)
            XCTAssertTrue(text.contains(owner))
            XCTAssertTrue(text.contains("SIL OPEN FONT LICENSE Version 1.1"))
        }
        XCTAssertEqual(ReaderWeight.allCases.map(\.axisValue), [300, 400, 500, 700])
        for weight in ReaderWeight.allCases {
            let kai = try XCTUnwrap(ReaderChineseFont.wenKai.font(size: 20, weight: weight))
            XCTAssertEqual(kai.fontName, "LXGWWenKaiLite-" + (weight == .bold ? "Medium" : weight.rawValue))
            let song = try XCTUnwrap(ReaderChineseFont.sourceHanSerif.font(size: 20, weight: weight))
            XCTAssertTrue(song.fontName.hasPrefix("SourceHanSerifCN"))
            let variation = CTFontCopyVariation(song as CTFont) as? [NSNumber: NSNumber]
            XCTAssertEqual(variation?[0x77676874]?.intValue, weight.axisValue)
            XCTAssertEqual(song.pointSize, 20)
        }
    }

    @MainActor
    func testBoldChinesePreservesLatinAndUsesTheChosenFamily() throws {
        for family in [ReaderChineseFont.wenKai, .sourceHanSerif] {
            let style = ReaderTypography(chinese: family, weight: .bold)
            let latin = style.font(size: 17)
            let string = NSMutableAttributedString(string: "Eddy中文", attributes: [.font: latin])
            style.typeset(string)
            XCTAssertEqual(string.attribute(.font, at: 0, effectiveRange: nil) as? UIFont, latin)
            XCTAssertNil(string.attribute(.strokeWidth, at: 0, effectiveRange: nil))
            let han = try XCTUnwrap(string.attribute(.font, at: 4, effectiveRange: nil) as? UIFont)
            XCTAssertEqual(han, family.font(size: 17, weight: .bold))
            let stroke = string.attribute(.strokeWidth, at: 4, effectiveRange: nil) as? NSNumber
            XCTAssertEqual((stroke?.doubleValue ?? 0) < 0, family == .wenKai)
        }
    }

    @MainActor
    func testMixedReaderTextPreservesOffsetsAndCode() throws {
        var style = ReaderTypography()
        let latin = style.font(size: style.size)
        XCTAssertNotEqual(latin.fontName, UIFont.systemFont(ofSize: style.size).fontName)
        let phrase = "🌊Eddy中文，晨光"
        let part = NSMutableAttributedString(string: phrase, attributes: [.font: latin])
        let code = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        part.append(NSAttributedString(string: "示例code", attributes: [.font: code]))
        style.tracking = 0.5
        style.typeset(part)
        let firstHan = (phrase as NSString).range(of: "中").location
        func font(_ offset: Int) -> UIFont? { part.attribute(.font, at: offset, effectiveRange: nil) as? UIFont }
        XCTAssertEqual(font(firstHan)?.fontName, "LXGWWenKaiLite-Regular")
        XCTAssertEqual(font(firstHan - 1), latin)
        XCTAssertEqual(font(phrase.utf16.count), code)
        XCTAssertEqual(part.string, phrase + "示例code")
        let gap = try XCTUnwrap(part.attribute(.kern, at: firstHan - 1, effectiveRange: nil) as? CGFloat)
        XCTAssertEqual(gap, style.size / 4 + style.tracking, accuracy: 0.01)
        XCTAssertNil(part.attribute(.kern, at: phrase.utf16.count + 1, effectiveRange: nil))
        style.chinese = .system
        style.mixedSpacing = false
        style.serif = false
        let base = style.font(size: style.size)
        let system = NSMutableAttributedString(string: phrase, attributes: [.font: base])
        style.typeset(system)
        XCTAssertEqual(base, UIFont.systemFont(ofSize: style.size))
        XCTAssertEqual(system.attribute(.font, at: firstHan, effectiveRange: nil) as? UIFont, base)
        XCTAssertNil(system.attribute(.kern, at: firstHan - 1, effectiveRange: nil))
    }
}

extension MobileTests {
    private var aiDefaults: AiSettingsView {
        AiSettingsView(
            translationProvider: ProviderView(protocol: .openAi, baseUrl: "https://translation.example.invalid/v1",
                                              model: "translate", maxConcurrency: 2),
            localTranslationEnabled: true, targetLanguage: "English", glossary: "Eddy = Eddy", syncTranslations: true,
            translationDailyLimit: 75,
            summaryProvider: nil, localSummaryEnabled: false, summaryLanguage: "简体中文", syncSummaries: false, summaryDailyLimit: 25,
            rules: [AutoRuleView(scope: .all, action: .translate, minChars: 1200, onlyForeign: true)]
        )
    }

    func testSubscriptionTranslationRulesPreserveBroaderRulesAndOtherActions() {
        let base = aiDefaults
        let folder = AutoRuleView(scope: .category(name: "Design"), action: .translate, minChars: 250, onlyForeign: false)
        let here = AutoRuleView(scope: .source(id: "one"), action: .translate, minChars: 0, onlyForeign: false)
        let other = AutoRuleView(scope: .source(id: "two"), action: .translate, minChars: 800, onlyForeign: true)
        let summary = AutoRuleView(scope: here.scope, action: .summarize, minChars: 1, onlyForeign: false)
        let tag = AutoRuleView(scope: .all, action: .tag, minChars: 200, onlyForeign: false)
        let current = AiSettingsView(translationProvider: base.translationProvider, localTranslationEnabled: true, targetLanguage: "French",
                                     glossary: base.glossary, syncTranslations: true, translationDailyLimit: 150,
                                     summaryProvider: nil, localSummaryEnabled: false, summaryLanguage: "English", syncSummaries: true,
                                     summaryDailyLimit: 25, rules: base.rules + [folder, here, summary, other, tag])
        var source = MobileTranslationRules(settings: current, sourceID: "one")
        XCTAssertEqual(source.rules, [here])
        XCTAssertEqual(source.merged(into: current), current)
        source.rules = [other, summary]
        let removed = source.merged(into: current)
        XCTAssertEqual(removed.rules, base.rules + [folder, summary, other, tag])
        XCTAssertEqual(removed.translationDailyLimit, 150)
        XCTAssertEqual(removed.targetLanguage, "French")
        source.rules = [here]
        let restored = source.merged(into: removed)
        XCTAssertEqual(restored.rules, removed.rules + [here])
        var all = MobileTranslationRules(settings: restored)
        all.rules.removeAll()
        let final = all.merged(into: restored)
        XCTAssertEqual(final.rules, [summary, tag])
        XCTAssertEqual(final.translationDailyLimit, 150)
        XCTAssertEqual(final.translationProvider, base.translationProvider)
        XCTAssertEqual(final.summaryDailyLimit, 25)
        XCTAssertTrue(final.syncSummaries)
    }

    func testMobileAIEditingOneRolePreservesNewerChangesForOtherRole() {
        let initial = aiDefaults
        var translation = MobileAIDraft(role: .translation, settings: initial)
        var summary = MobileAIDraft(role: .summary, settings: initial)
        XCTAssertEqual(translation.merged(into: initial), initial)
        XCTAssertEqual(summary.merged(into: initial), initial)

        summary.localEnabled = true
        summary.baseURL = " https://summary.example.invalid/v1beta "
        summary.api = .gemini
        summary.model = " summary "
        summary.concurrency = 3
        summary.language = " French "
        summary.syncResults = true
        let synced = summary.merged(into: initial)
        XCTAssertEqual(synced.translationProvider, initial.translationProvider)
        XCTAssertEqual(synced.glossary, initial.glossary)
        XCTAssertEqual(synced.summaryProvider, ProviderView(protocol: .gemini, baseUrl: "https://summary.example.invalid/v1beta",
                                                          model: "summary", maxConcurrency: 3))
        translation.language = "简体中文"
        translation.glossary = "term = 术语"
        translation.syncResults = false
        let final = translation.merged(into: synced)
        XCTAssertEqual(final.targetLanguage, "简体中文")
        XCTAssertEqual(final.glossary, "term = 术语")
        XCTAssertFalse(final.syncTranslations)
        XCTAssertEqual(final.summaryProvider, synced.summaryProvider)
        XCTAssertEqual(final.summaryLanguage, "French")
        XCTAssertTrue(final.syncSummaries)
        XCTAssertEqual(final.translationDailyLimit, initial.translationDailyLimit)
        XCTAssertEqual(final.summaryDailyLimit, initial.summaryDailyLimit)
        XCTAssertEqual(final.rules, initial.rules)
    }

    func testMobileAIValidatesProviderBeforeSavingOrReusingKey() {
        var draft = MobileAIDraft(role: .translation, settings: aiDefaults)
        XCTAssertNil(draft.problem)
        XCTAssertTrue(draft.sameServer)
        for address in ["", "invalid", "https://user@example.invalid", "https://example.invalid?query", "https://example.invalid#fragment"] {
            draft.baseURL = address
            XCTAssertNotNil(draft.problem)
            XCTAssertNil(draft.provider)
        }
        for address in ["https://another.example.invalid", "http://translation.example.invalid", "https://translation.example.invalid:8080"] {
            draft.baseURL = address
            XCTAssertNil(draft.problem)
            XCTAssertFalse(draft.sameServer)
        }
        draft.model = ""
        XCTAssertNotNil(draft.problem)
        draft.baseURL = ""
        XCTAssertNil(draft.problem)
        XCTAssertNil(draft.merged(into: aiDefaults).translationProvider)
        draft.language = "  "
        XCTAssertNotNil(draft.problem)
    }

    private final class FailingKeychain: PlatformServices, @unchecked Sendable {
        private var secrets: [String: String] = [:]
        var refused = false
        func secretsAvailable() -> Bool { true }
        func secretGet(key: String) -> String? { secrets[key] }
        func secretSet(key: String, value: String) -> Bool { secrets[key] = value; return true }
        func secretDelete(key: String) -> Bool { refused = true; return false }
        func secretClear() -> Bool { secrets.removeAll(); return true }
        func secretUpdate(values: [String: String], removing: [String]) -> Bool {
            guard removing.isEmpty else { refused = true; return false }
            secrets.merge(values) { _, replacement in replacement }
            return true
        }
        func log(level: String, message: String) {}
    }

    func testHostChangeAndRemovalAreOneTransaction() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let platform = FailingKeychain()
        let engine = try EddyEngine(dataDir: dir.path, platform: platform, defaultCacheLimit: 64 * 1024 * 1024)
        try engine.commitAiSettings(settings: aiDefaults, translation: .set(key: UUID().uuidString), summary: .keep)
        let original = try engine.aiSettingsSnapshot()
        XCTAssertTrue(original.hasTranslationKey)
        platform.refused = false
        var draft = MobileAIDraft(role: .translation, settings: original.settings)
        draft.baseURL = "https://other.example.invalid"
        XCTAssertThrowsError(try draft.commit(to: engine, removeKey: true, newKey: nil, reuseKey: false))
        XCTAssertTrue(platform.refused)
        XCTAssertEqual(try engine.aiSettingsSnapshot(), original)
    }

    func testProviderEditsDoNotRevertConcurrentSync() {
        var local = MobileAIDraft(role: .translation, settings: aiDefaults)
        local.concurrency = 4
        local.model = "new"
        let latest = AiSettingsView(translationProvider: aiDefaults.translationProvider, localTranslationEnabled: true, targetLanguage: "French",
                                    glossary: "old = ancien", syncTranslations: false, translationDailyLimit: 12,
                                    summaryProvider: nil, localSummaryEnabled: false, summaryLanguage: "Italian", syncSummaries: true,
                                    summaryDailyLimit: 20, rules: [])
        let merged = local.merged(into: latest)
        XCTAssertEqual(merged.translationProvider?.maxConcurrency, 4)
        XCTAssertEqual(merged.translationProvider?.model, "new")
        XCTAssertEqual(merged.targetLanguage, "French")
        XCTAssertEqual(merged.glossary, latest.glossary)
        XCTAssertFalse(merged.syncTranslations)
        XCTAssertEqual(merged.rules, [])
        var summary = MobileAIDraft(role: .summary, settings: aiDefaults)
        summary.model = "model"
        summary.baseURL = "https://summary.example.invalid"
        XCTAssertEqual(summary.merged(into: latest).summaryLanguage, "Italian")
        XCTAssertTrue(summary.merged(into: latest).syncSummaries)
    }

    private final class AccountEngine: EddyEngine, @unchecked Sendable {
        var stopped = false
        override func stopLiveSync() { stopped = true }
        override func feedIcon(sourceId: String) async throws -> ImageData? {
            try await Task.sleep(for: .seconds(10))
            return nil
        }
        var paired = true
        var block: SyncBlock? = .revoked(message: "Removed")
        override func setSyncListener(listener: SyncListener?) {}
        override func status() throws -> StatusView {
            StatusView(mode: paired ? .server : .unconfigured, account: nil, lastRefresh: nil, lastError: nil,
                       serverOnline: paired, syncBlock: block, pendingUploads: 0, rejectedUploads: 0,
                       offlineRefresh: false, sync: nil)
        }
        override func disconnectServer() async throws { paired = false; block = nil }
        override func connectServer(url: String, pairingCode: String, deviceName: String) async throws -> ServerStatusView {
            XCTAssertFalse(paired)
            paired = true
            return ServerStatusView(url: url, serverId: "new", account: nil, cursor: 0,
                                    videoCapable: false, version: "test", docSchema: nil)
        }
        override func signOutAndErase(discardUnsent: Bool) async throws -> SignOutView {
            SignOutView(erased: discardUnsent, unsent: discardUnsent ? 0 : 3)
        }
        override func overview() throws -> OverviewView { throw CancellationError() }
    }

    @MainActor
    func testRevokedDeviceCanDisconnectAndPairThenConfirmUnsentErase() async throws {
        let engine = AccountEngine(noHandle: .init())
        let model = MobileModel(engine: engine)
        model.refreshStatus()
        XCTAssertEqual(model.status?.syncBlock, .revoked(message: "Removed"))
        try await model.disconnect()
        XCTAssertEqual(model.status?.mode, .unconfigured)
        _ = try await model.pair(url: "https://example.invalid", code: "test", device: "Test")
        XCTAssertEqual(model.status?.mode, .server)
        XCTAssertNil(model.status?.syncBlock)
        let warning = try await model.signOut(discardUnsent: false)
        XCTAssertEqual(warning.unsent, 3)
        XCTAssertFalse(model.erased)
        _ = try await model.signOut(discardUnsent: true)
        XCTAssertTrue(model.erased)
        XCTAssertNil(model.engine)
        XCTAssertTrue(model.retiredEngine === engine)
        XCTAssertTrue(engine.stopped)
    }

    func testOnlineServerNeverMasksSyncBlock() throws {
        let engine = AccountEngine(noHandle: .init())
        let holds: [(SyncBlock, String)] = [
            (.upgradeRequired(message: "Test"), "Update Required"),
            (.revoked(message: "Test"), "Device Removed"),
            (.offline(message: "Test"), "Offline")
        ]
        for (hold, title) in holds {
            engine.block = hold
            let state = MobileServerState(try engine.status())
            XCTAssertFalse(state.connected)
            XCTAssertEqual(state.title, title)
            XCTAssertTrue(state.detail?.contains("Test") == true)
        }
        engine.block = nil
        XCTAssertTrue(MobileServerState(try engine.status()).connected)
        engine.paired = false
        XCTAssertFalse(MobileServerState(try engine.status()).connected)
    }
}

extension MobileTests {
    private class ReaderEngine: EddyEngine, @unchecked Sendable {
        var modes = [String: String]()
        var leaves = [String]()
        var translationError: EddyError?
        var routes = [(server: Bool?, force: Bool, accepted: Bool)]()
        var progressHash: String?
        override func leaveTranslation(itemId: String) { leaves.append(itemId) }
        override func recordProgressVersioned(itemId: String, expectedHash: String, blockId: String,
                                              offset: UInt32, atEnd: Bool, force: Bool) throws -> Double? {
            XCTAssertFalse(Thread.isMainThread)
            progressHash = expectedHash
            return atEnd ? 1 : 0.001
        }
        override func readingMode(itemId: String, hash: String) -> String? { modes[itemId + hash] }
        override func rememberMode(itemId: String, hash: String, mode: String) throws { modes[itemId + hash] = mode }
        override func status() throws -> StatusView { throw CancellationError() }
        override func translateRouted(itemId: String, force: Bool, automatic: Bool, server: Bool?, acceptChange: Bool,
                                      listener: TranslationListener?) async throws -> TranslationView {
            routes.append((server, force, acceptChange))
            if let translationError { throw translationError }
            return try await translate(itemId: itemId, force: force, listener: listener)
        }
        override func summarizeRouted(itemId: String, force: Bool, automatic: Bool, server: Bool?) async throws -> SummaryView {
            try await summarize(itemId: itemId, force: force)
        }
        var settings: AiSettingsView?
        var keyed = false
        var cached = false
        var fetchFullText = false
        var backgroundFinished = false
        var autoTranslate = false
        var shown: String?
        var releaseFetch: AsyncStream<Void>?
        var linkOnly = false
        var opensExtracted = false
        var missing = false
        var failFetch = false
        var manualFetches = 0
        var feedSwitches = 0
        var ruleRuns = 0
        var readWrites = 0

        override func document(itemId: String) async throws -> DocumentView? {
            missing ? nil : article(full: opensExtracted)
        }
        private func article(full: Bool) -> DocumentView {
            DocumentView(contentHash: full ? "v2" : "v1", origin: full ? .extracted : .feed, format: .article, sourceUrl: nil,
                         blocks: linkOnly && !full ? [] : [BlockView(id: "first", quoteDepth: 0, commentDepth: 0,
                                                                     kind: .paragraph(runs: []))],
                         pages: [])
        }
        var resume: ResumePointView?
        override func resumePoint(itemId: String) throws -> ResumePointView? { resume }
        override func hasFeedContent(itemId: String) throws -> Bool { !linkOnly && !missing }
        override func fullTextOnOpen(itemId: String) throws -> Bool { fetchFullText }
        override func applyReaderRules(itemId: String, shown: String?) async throws -> RulesOnOpenView {
            ruleRuns += 1
            self.shown = shown
            if let releaseFetch { for await _ in releaseFetch {} }
            if failFetch { throw URLError(.notConnectedToInternet) }
            let newer = (fetchFullText || backgroundFinished) && shown != "v2"
            return RulesOnOpenView(document: newer ? article(full: true) : nil,
                                   fullTextError: nil, summarize: false, translate: autoTranslate)
        }
        override func setRead(itemId: String, read: Bool) async throws {
            if read { readWrites += 1 }
        }
        override func setFullText(itemId: String, on: Bool) async throws -> DocumentView {
            if !on {
                feedSwitches += 1
                return article(full: false)
            }
            return try await fetchFullText(itemId: itemId)
        }
        override func fetchFullText(itemId: String) async throws -> DocumentView {
            manualFetches += 1
            if failFetch { throw URLError(.notConnectedToInternet) }
            return article(full: true)
        }
        override func aiSettings() throws -> AiSettingsView { try XCTUnwrap(settings) }
        override func hasAiRoleKey(role: AiRoleView) -> Bool { keyed }
        override func cancelTranslation(itemId: String) {}
        override func cachedSummary(itemId: String) throws -> SummaryView? {
            cached ? SummaryView(tldr: "Saved summary", points: [], cached: true) : nil
        }
        override func cachedTranslation(itemId: String) throws -> TranslationView? {
            cached ? TranslationView(contentHash: "v1", targetLanguage: "English", segments: ["first": "Saved"],
                                     cached: true, complete: true) : nil
        }
        override func translate(itemId: String, force: Bool, listener: TranslationListener?) async throws -> TranslationView {
            XCTAssertNotNil(listener)
            return TranslationView(contentHash: fetchFullText || backgroundFinished ? "v2" : "v1",
                                   targetLanguage: "English", segments: ["first": "New"],
                                   cached: false, complete: true)
        }
        override func summarize(itemId: String, force: Bool) async throws -> SummaryView {
            if force { throw URLError(.notConnectedToInternet) }
            return SummaryView(tldr: "New summary", points: ["One"], cached: false)
        }
    }

    private final class RotationEngine: ReaderEngine, @unchecked Sendable {
        let translationGate = AsyncStream<Void>.makeStream()
        var requests = 0
        var cancellations = 0

        override func setSyncListener(listener: SyncListener?) {}
        override func item(id: String) throws -> ItemView? { nil }
        override func items(query: ItemQueryView) throws -> [ItemView] { [] }
        override func overview() throws -> OverviewView { throw URLError(.notConnectedToInternet) }
        override func image(url: String, page: String?) async throws -> ImageData { throw URLError(.notConnectedToInternet) }
        override func setTranslationFocus(itemId: String, blockId: String) {}
        override func translatedRuns(text: String) -> [RunView] {
            [RunView(text: text, style: 0, link: nil, math: false, image: nil)]
        }
        override func document(itemId: String) async throws -> DocumentView? {
            let blocks = (0..<60).map { i in
                let run = RunView(text: "Paragraph \(i) " + String(repeating: "reading ", count: 15),
                                  style: 0, link: nil, math: false, image: nil)
                return BlockView(id: i == 0 ? "first" : "b\(i)", quoteDepth: 0, commentDepth: 0,
                                 kind: .paragraph(runs: [run]))
            }
            return DocumentView(contentHash: "v1", origin: .feed, format: .article,
                                sourceUrl: nil, blocks: blocks, pages: [])
        }

        override func cancelTranslation(itemId: String) { cancellations += 1 }
        override func translate(itemId: String, force: Bool, listener: TranslationListener?) async throws -> TranslationView {
            requests += 1
            listener?.onBatch(segments: ["first": "Partial"])
            for await _ in translationGate.stream {}
            return try await super.translate(itemId: itemId, force: force, listener: listener)
        }
    }

    @MainActor
    func testDuoFocusYieldsOnlyAtBrowserHistoryEdge() {
        for x: CGFloat in [0, 15, 30] {
            XCTAssertTrue(PaneSwipe.yieldsToBrowser(x: x, canGoBack: true))
            XCTAssertFalse(PaneSwipe.yieldsToBrowser(x: x, canGoBack: false))
        }
        XCTAssertFalse(PaneSwipe.yieldsToBrowser(x: 31, canGoBack: true))
    }

    @MainActor
    func testGallerySessionAndRailAcrossUnfold() {
        let engine = ReaderEngine(noHandle: .init())
        let browser = GalleryBrowser()
        let compact = browser.session(engine: engine, scope: .all, unreadOnly: false, changed: {})
        compact.listing.resize(width: 390, height: 154)
        compact.position.anchor = "top"
        browser.open("post", in: compact)
        compact.position.pages["post"] = 3
        let split = browser.session(engine: engine, scope: .all, unreadOnly: false, changed: {})
        split.listing.resize(width: 951, height: 154)
        XCTAssertTrue(compact.listing === split.listing)
        XCTAssertEqual(browser.opened?.position.openedID, "post")
        XCTAssertEqual(split.position.pages["post"], 3)
        XCTAssertEqual(split.position.anchor, "top")
        browser.opened = nil
        XCTAssertEqual(compact.position.anchor, "post")
        let unread = browser.session(engine: engine, scope: .all, unreadOnly: true, changed: {})
        XCTAssertNil(unread.position.anchor)
        XCTAssertNil(unread.position.pages["post"])
        let restored = browser.session(engine: engine, scope: .all, unreadOnly: false, changed: {})
        XCTAssertEqual(restored.position.anchor, "post")
        XCTAssertEqual(restored.position.pages["post"], 3)
        XCTAssertTrue(MobilePanes.readerVisible(split: true, docked: false, place: .list, sources: false, mode: .feeds))
        XCTAssertFalse(MobilePanes.readerVisible(split: true, docked: true, place: .reader, sources: false, mode: .gallery))
        XCTAssertFalse(MobilePanes.readerVisible(split: true, docked: true, place: .reader, sources: true, mode: .library))
        XCTAssertFalse(MobilePanes.readerVisible(split: false, docked: false, place: .list, sources: false, mode: .feeds))
    }

    @MainActor
    func testBrowserIgnoresCancelledAndSupersededNavigationErrors() throws {
        let url = try XCTUnwrap(URL(string: "https://reader.example.test/"))
        let page = BrowserPage(url: url, engine: ReaderEngine(noHandle: .init()))
        let web = page.view
        let first = try XCTUnwrap(web.loadHTMLString("first", baseURL: url))
        let second = try XCTUnwrap(web.loadHTMLString("second", baseURL: url))
        page.webView(web, didStartProvisionalNavigation: first)
        page.webView(web, didStartProvisionalNavigation: second)
        page.webView(web, didFail: first, withError: URLError(.timedOut))
        page.webView(web, didFinish: first)
        XCTAssertTrue(page.busy)
        XCTAssertNil(page.message)
        page.webView(web, didFailProvisionalNavigation: second, withError: URLError(.cancelled))
        XCTAssertNil(page.message)
        page.webView(web, didStartProvisionalNavigation: second)
        page.message = "Previous error"
        page.webView(web, didFinish: second)
        XCTAssertNil(page.message)
        XCTAssertNil(BrowserLink(try XCTUnwrap(URL(string: "javascript:alert(1)"))))
    }

    @MainActor
    func testBrowserPageIsLocalAndResetsOnNavigation() async throws {
        let engine = ReaderEngine(noHandle: .init())
        engine.settings = aiDefaults
        let url = try XCTUnwrap(URL(string: "https://reader.example.test/"))
        XCTAssertNil(BrowserLink(URL(fileURLWithPath: "/private")))
        let page = BrowserPage(url: url, engine: engine)
        XCTAssertTrue(page.view.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(BrowserStorage.allowed(url))
        BrowserStorage.toggle(url)
        XCTAssertTrue(BrowserStorage.allowed(url))
        XCTAssertFalse(BrowserStorage.allowed(try XCTUnwrap(URL(string: "https://other.example.test/"))))
        BrowserStorage.toggle(url)
        page.view.loadHTMLString("<html><body><nav>Links</nav><article><p>A long passage from a test article for a local browser.</p></article></body></html>", baseURL: url)
        for _ in 0..<200 where page.busy { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(page.busy)
        page.toggleReader()
        let display = try await page.view.evaluateJavaScript("getComputedStyle(document.querySelector('nav')).display")
        XCTAssertEqual(display as? String, "none")
        page.translate(.translation)
        XCTAssertEqual(page.language,.original)
        XCTAssertEqual(page.needsSetup?.id,.translation)
        engine.keyed = true
        XCTAssertTrue(page.configured(.translation))
        var draft = MobileAIDraft(role: .translation, settings: aiDefaults)
        draft.localEnabled = false
        engine.settings = draft.merged(into: aiDefaults)
        XCTAssertFalse(page.configured(.translation))
        page.summary = SummaryView(tldr: "Old", points: [], cached: false)
        _ = try await page.view.evaluateJavaScript("history.pushState({}, '', '/next')")
        for _ in 0..<100 where page.reader { try await Task.sleep(for: .milliseconds(10)) }
        let removed = try await page.view.evaluateJavaScript("!document.getElementById('eddy-reader-style')")
        XCTAssertEqual(removed as? Bool, true)
        XCTAssertEqual(page.url.path, "/next")
        XCTAssertFalse(page.reader)
        XCTAssertNil(page.summary)
        XCTAssertNil(page.needsSetup)
        XCTAssertFalse(page.translator.translating)
        XCTAssertEqual(page.language,.original)
    }

    @MainActor
    func testManualChoiceSurvivesRulesOnlyForSameVersion() async throws {
        let prior = UserDefaults.standard.string(forKey: "reader.translationMode")
        defer { UserDefaults.standard.set(prior, forKey: "reader.translationMode") }
        let engine = ReaderEngine(noHandle: .init())
        let first = makeReader(engine)
        engine.keyed = true
        engine.cached = true
        await first.open()
        XCTAssertEqual(first.language, .original)
        first.choose(.translation)
        XCTAssertEqual(first.preferred, .translation)
        first.toggleTranslation()
        XCTAssertEqual(first.language, .original)
        first.close()
        engine.autoTranslate = true
        let same = makeReader(engine)
        await same.open()
        XCTAssertEqual(same.language, .original)
        engine.backgroundFinished = true
        await same.applyRules()
        XCTAssertEqual(same.language, .translation)
        same.close()
    }

    func testDuoUsesSystemEdgeAndDivision() {
        XCTAssertTrue(ReaderColumns(size: CGSize(width: 951, height: 669), edge: .leading, division: nil).split)
        XCTAssertFalse(ReaderColumns(size: CGSize(width: 669, height: 951), edge: nil, division: nil).split)
        XCTAssertFalse(ReaderColumns(size: CGSize(width: 466, height: 678), edge: .trailing, division: nil).split)
        let split = ReaderColumns(size: CGSize(width: 951, height: 669), edge: .trailing,
                                  division: CGRect(x: 470, y: 0, width: 11, height: 669))
        XCTAssertEqual(split.listWidth + split.gap, 481)
        XCTAssertFalse(ReaderColumns(size: CGSize(width: 844, height: 390), edge: nil, division: nil).split)
        let portrait = ReaderColumns(size: CGSize(width: 669, height: 951), edge: nil, division: nil,
                                     hasInactiveDivision: true)
        XCTAssertTrue(portrait.duo)
        XCTAssertFalse(portrait.split)
        XCTAssertFalse(ReaderColumns(size: CGSize(width: 1024, height: 768), edge: nil, division: nil).duo)
        // The bar can disappear for a layout pass while the cover unfolds.
        let unfolded = CGSize(width: 867, height: 635)
        XCTAssertFalse(ReaderColumns(size: unfolded, edge: nil, division: nil).split)
        XCTAssertTrue(ReaderColumns(size: unfolded, edge: nil, division: nil, knownDuo: true).split)
        XCTAssertFalse(ReaderColumns(size: CGSize(width: 466, height: 562), edge: nil, division: nil, knownDuo: true).split)
    }

    func testDuoHalfFoldUsesPhysicalHalvesAndKeepsFlatWidths() {
        // The window excludes the 84 pt rail on the trailing half.
        let size = CGSize(width: 867, height: 669)
        let fold = CGRect(x: 455.5, y: 0, width: 40, height: 669)
        let folded = ReaderColumns(size: size, edge: .trailing, division: fold, preferred: 386)
        XCTAssertTrue(folded.locked)
        XCTAssertNil(folded.horizontalFold)
        XCTAssertEqual(folded.listWidth, fold.minX)
        XCTAssertEqual(folded.clampedSidebarWidth(349), fold.minX)
        XCTAssertEqual(folded.listWidth + folded.gap, fold.maxX)
        let flat = ReaderColumns(size: size, edge: .trailing, division: nil, hasInactiveDivision: true, preferred: 386)
        XCTAssertFalse(flat.locked)
        XCTAssertEqual(flat.listWidth, 386)
        XCTAssertEqual(flat.clampedSidebarWidth(349), 349)
        let portrait = CGSize(width: 669, height: 951)
        XCTAssertFalse(ReaderColumns(size: portrait, edge: nil, division: fold).locked)
        let across = CGRect(x: 0, y: 455.5, width: 669, height: 40)
        XCTAssertNil(ReaderColumns(size: size, edge: nil, division: across).horizontalFold)
        let columns = ReaderColumns(size: portrait, edge: nil, division: across)
        XCTAssertEqual(columns.horizontalFold, across)
        XCTAssertFalse(columns.split)
        let pad = DuoPadLayout(fold: columns.horizontalFold, size: portrait, fraction: 0.5)
        XCTAssertEqual(pad?.top, across.minY)
        XCTAssertEqual(pad?.bottom, across.minY)
        XCTAssertEqual(pad?.list, portrait.width / 2)
        XCTAssertEqual(pad?.resized(-400), 230)
        XCTAssertEqual(pad?.resized(400), portrait.width - 270)
        XCTAssertNil(DuoPadLayout(fold: nil, size: portrait, fraction: 0.5))
    }

    @MainActor
    func testDuoPortraitFoldRestoresOnlyStaleTextInsets() {
        let text = UITextView(usingTextLayoutManager: true)
        text.frame = CGRect(x: 0, y: 0, width: 669, height: 455)
        text.textContainerInset = UIEdgeInsets(top: 142, left: 20, bottom: 162, right: 20)
        text.contentSize.height = 2073
        text.contentOffset.y = 760
        let before = ArticleTextView.Coordinator.Viewport(text)
        text.textContainerInset = UIEdgeInsets(top: 92, left: 20, bottom: 10, right: 20)
        text.contentSize.height = 2073
        text.contentOffset.y = 724
        before.restore(in: text)
        XCTAssertEqual(text.contentOffset.y, 760)
        XCTAssertEqual(text.contentSize.height, 1871)
        text.contentSize.height = 1900
        before.restore(in: text)
        XCTAssertEqual(text.contentSize.height, 1900)
    }

    @MainActor
    func testFoldRestoresScrubbedViewportAcrossCompactAndWideMargins() async throws {
        let engine = RotationEngine(noHandle: .init())
        let session = makeReader(engine)
        let blocks = (1...40).map { number in
            let run = RunView(text: "Reader paragraph \(number). A quiet walk along the river.",
                              style: 0, link: nil, math: false, image: nil)
            return BlockView(id: String(number), quoteDepth: 0, commentDepth: 0, kind: .paragraph(runs: [run]))
        }
        let doc = DocumentView(contentHash: "fold", origin: .feed, format: .article, sourceUrl: nil, blocks: blocks, pages: [])
        let style = MobileTextStyle(typography: ReaderTypography(), language: .original, translationRevision: 0)
        weak var viewport: ArticleTextView.ReaderTextView?
        func view(folded: Bool) -> ArticleTextView {
            let edge = style.typography.margin.horizontalInset(containerWidth: 669, compactLayout: folded)
            let insets = UIEdgeInsets(top: folded ? 92 : 74, left: edge, bottom: folded ? 10 : 162, right: edge)
            return ArticleTextView(session: session, item: readerItem, document: doc, style: style, target: nil,
                                   visible: true, trackpad: folded, width: 669, insets: insets, previous: nil, next: nil,
                                   navigate: { _ in }, onTap: {}, onScroll: { _ in },
                                   onPositioned: { viewport = $0 as? ArticleTextView.ReaderTextView })
        }
        let host = UIHostingController(rootView: view(folded: true))
        host.safeAreaRegions = []
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.isHidden = false
        defer { window.isHidden = true }
        parent.addChild(host)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)

        func fold(_ folded: Bool) async throws {
            host.rootView = view(folded: folded)
            host.view.frame = CGRect(x: 0, y: 0, width: 669, height: folded ? 455.6667 : 951)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
        }

        try await fold(true)
        let text = try XCTUnwrap(viewport)
        let driver = DuoScrollDriver()
        // The first movement lets UIKit commit TextKit’s estimated height.
        driver.beginScrubbing(text)
        driver.seek(0.1, in: text)
        try await Task.sleep(for: .milliseconds(150))
        driver.seek(0.5, in: text)
        let initial = text.contentOffset.y
        let coordinator = try XCTUnwrap(text.delegate as? ArticleTextView.Coordinator)
        let block = try XCTUnwrap(coordinator.position()?.block)
        try await fold(false)
        XCTAssertEqual(text.textContainerInset.left, 28)
        try await fold(true)
        XCTAssertTrue(text === viewport)
        XCTAssertEqual(text.textContainerInset.left, 20)
        XCTAssertEqual(coordinator.position()?.block, block)
        XCTAssertEqual(text.contentOffset.y, initial, accuracy: 1)
        XCTAssertEqual(session.progress, 0.5, accuracy: 0.02)
    }

    @MainActor
    func testTrackpadPullAccumulatesOnlyExcessTravelAndReverses() {
        let view = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        view.contentSize = CGSize(width: 300, height: 800)
        view.contentInset = UIEdgeInsets(top: 30, left: 0, bottom: 10, right: 0)
        let driver = DuoScrollDriver()
        func pan(_ delta: CGFloat) -> ReadingPull? {
            driver.pan(delta, in: view, previousID: "before", nextID: "after")
        }
        driver.seek(0, in: view)
        XCTAssertNil(pan(-24))
        XCTAssertEqual(pan(-71)?.armed, false)
        XCTAssertEqual(pan(-1)?.armed, true)
        XCTAssertEqual(pan(1)?.targetID, "before")
        XCTAssertNil(pan(100))
        XCTAssertEqual(view.contentOffset.y, -25)
        XCTAssertNil(pan(435 + 20))
        XCTAssertEqual(pan(72)?.targetID, "after")
        XCTAssertEqual(pan(1)?.armed, true)
        XCTAssertEqual(view.contentOffset.y, 410)
        driver.stop()
        XCTAssertNil(pan(5))
        XCTAssertNil(driver.pan(120, in: view, previousID: "before", nextID: nil))
        XCTAssertNil(pan(-10))
        XCTAssertEqual(view.contentOffset.y, 400)
    }

    @MainActor
    func testDuoTrackpadStaysWithinVisibleContent() {
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        scroll.contentSize = CGSize(width: 500, height: 1200)
        scroll.contentInset = UIEdgeInsets(top: 30, left: 0, bottom: 10, right: 0)
        scroll.contentOffset = CGPoint(x: 70, y: 0)
        let driver = DuoScrollDriver()
        driver.move(-500, in: scroll)
        XCTAssertEqual(scroll.contentOffset, CGPoint(x: 70, y: -30))
        XCTAssertEqual(DuoScrollDriver.fraction(scroll), 0)
        driver.seek(0.5, in: scroll)
        XCTAssertEqual(scroll.contentOffset, CGPoint(x: 70, y: 390))
        XCTAssertEqual(DuoScrollDriver.fraction(scroll), 0.5)
        driver.move(900, in: scroll)
        XCTAssertEqual(scroll.contentOffset, CGPoint(x: 70, y: 810))
        XCTAssertFalse(driver.move(20, in: scroll))
        XCTAssertEqual(DuoScrollDriver.fraction(scroll), 1)
        scroll.contentSize.height = 100
        driver.seek(0.5, in: scroll)
        XCTAssertEqual(scroll.contentOffset.y, -30)
        XCTAssertEqual(DuoScrollDriver.fraction(scroll), 1)
    }

    func testDuoListWidthAndLayerTravel() {
        let size = CGSize(width: 951, height: 669)
        func columns(_ width: CGFloat) -> ReaderColumns {
            ReaderColumns(size: size, edge: .trailing, division: nil, preferred: width)
        }
        XCTAssertEqual(columns(470).previewWidth(translation: -60, canRead: true), 410)
        XCTAssertEqual(columns(410).listWidth, 410)
        XCTAssertEqual(columns(410).previewWidth(translation: -300, canRead: false), 332)
        XCTAssertEqual(columns(410).previewWidth(translation: -300, canRead: true), 110)
        XCTAssertEqual(columns(410).previewWidth(translation: -500, canRead: true), 0)
        XCTAssertEqual(columns(410).previewWidth(translation: -78, canRead: true), 332)
        XCTAssertEqual(columns(410).expandedListWidth(sidebar: 336, progress: 0), 410)
        XCTAssertEqual(columns(410).expandedListWidth(sidebar: 336, progress: 1) + 336, size.width)
        XCTAssertEqual(columns(800).listWidth + columns(800).gap, size.width - 380)
        let drag = PaneDrag()
        func track(_ place: PaneTrack.Place, canRead: Bool = true) -> PaneTrack {
            PaneTrack(drag: drag, place: place, width: 360, sidebar: 336, canRead: canRead)
        }
        XCTAssertEqual(track(.reader).duoDestination(for: 120), .list)
        XCTAssertEqual(track(.list).duoDestination(for: 120), .sidebar)
        XCTAssertEqual(track(.sidebar).duoDestination(for: -120), .list)
        XCTAssertEqual(track(.list).duoDestination(for: -120), .reader)
        XCTAssertEqual(track(.list, canRead: false).duoDestination(for: -120), .list)
        XCTAssertEqual(track(.reader).duoDestination(for: -120), .reader)
        XCTAssertEqual(track(.sidebar).duoDestination(for: 120), .sidebar)
        XCTAssertEqual(track(.list).duoDestination(for: 0), .list)
        drag.distance = 168
        XCTAssertEqual(track(.reader).offset, -360 + 168)
        XCTAssertEqual(track(.list).offset, 168)
        XCTAssertEqual(track(.list).side, 0.5)
        XCTAssertEqual(track(.reader).side, 0)
        drag.distance = -168
        XCTAssertEqual(track(.sidebar).side, 0.5)
        XCTAssertEqual(track(.list).offset, -168)
    }

    func testDuoSidebarWidthPreservesRoomForBothPanes() {
        for width: CGFloat in [760, 867, 951] {
            let columns = ReaderColumns(size: CGSize(width: width, height: 669), edge: .trailing,
                                        division: nil, preferred: 410)
            XCTAssertEqual(columns.clampedSidebarWidth(210), 320)
            XCTAssertEqual(columns.clampedSidebarWidth(393), 393)
            let widest = columns.clampedSidebarWidth(900)
            XCTAssertEqual(widest, width - 332)
            XCTAssertEqual(columns.expandedListWidth(sidebar: widest, progress: 1), 332)
            XCTAssertEqual(columns.expandedListWidth(sidebar: widest, progress: 0), columns.listWidth)
        }
    }

    @MainActor
    func testCompactOcclusionKeepsLiveTranslationAndItemSwitchLeaves() async throws {
        let engine = RotationEngine(noHandle: .init())
        engine.keyed = true
        defer { engine.translationGate.continuation.finish() }
        let reader = makeReader(engine)
        await reader.open()
        reader.choose(.bilingual)
        for _ in 0..<100 where engine.requests == 0 { try await Task.sleep(for: .milliseconds(10)) }
        reader.atTextEnd = true
        reader.report(block: "first", offset: 4)
        engine.backgroundFinished = true
        reader.setVisible(false)
        await reader.writing?.value
        XCTAssertEqual(engine.progressHash, "v1")
        for _ in 0..<100 where reader.translation == nil { try await Task.sleep(for: .milliseconds(10)) }
        reader.setVisible(true)
        XCTAssertTrue(reader.translating)
        XCTAssertEqual(reader.translation?.segments["first"], "Partial")
        XCTAssertEqual(engine.requests, 1)
        XCTAssertEqual(engine.leaves, [])
        XCTAssertEqual(engine.cancellations, 0)
        reader.close()
        XCTAssertEqual(engine.leaves, [readerItem.id])
        XCTAssertEqual(engine.cancellations, 0)
        let next = makeReader(engine, linkOnly: true)
        await next.open()
        next.choose(.bilingual)
        for _ in 0..<100 where engine.requests == 1 { try await Task.sleep(for: .milliseconds(10)) }
        next.pauseTranslation()
        XCTAssertEqual(engine.cancellations, 1)
        next.close()
    }

    @MainActor
    func testMountedReaderOnlyLeavesWhenItemIdentityChanges() async throws {
        let engine = RotationEngine(noHandle: .init())
        engine.settings = aiDefaults
        engine.keyed = true
        engine.autoTranslate = true
        defer { engine.translationGate.continuation.finish() }
        let store = MobileModel(engine: engine)
        let next = ItemView(id: "second", kind: .feed, format: .article, title: "Next", url: nil,
                            author: nil, sourceId: nil, sourceTitle: nil, publishedAt: 0, readingState: .unread, read: false,
                            starred: false, progress: 0, finished: false, excerpt: nil, lang: nil,
                            textLen: 1000, seriesId: nil, chapterIndex: nil, chapterLevel: 0, lastReadAt: nil)
        func surface(_ item: ItemView, visible: Bool) -> some View {
            MobileReader(engine: engine, reading: MobileReading(item: item, contents: [readerItem, next]),
                         visible: visible, track: nil, back: nil, navigate: { _ in }, changed: {})
                .environment(store)
                .frame(width: 390, height: 660)
        }
        let host = UIHostingController(rootView: surface(readerItem, visible: true))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<100 where engine.requests == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(engine.requests, 1)
        for visible in [false, true] {
            host.rootView = surface(readerItem, visible: visible)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(engine.leaves, [])
            XCTAssertEqual(engine.requests, 1)
        }
        engine.autoTranslate = false
        host.rootView = surface(next, visible: true)
        for _ in 0..<100 where engine.leaves.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(engine.leaves, [readerItem.id])
        XCTAssertEqual(engine.cancellations, 0)
    }

    @MainActor
    func testProviderConfirmationRoutesBothChoicesToTypedTarget() async throws {
        for target in [true, false] {
            for restart in [true, false] {
                let engine = ReaderEngine(noHandle: .init())
                engine.keyed = true
                let reader = makeReader(engine)
                await reader.open()
                engine.translationError = .ProviderChanged(targetServer: target, message: "Different executor")
                reader.choose(.bilingual, server: !target)
                for _ in 0..<100 where reader.translating { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertEqual(reader.pendingTargetServer, target)
                engine.translationError = nil
                if restart { reader.translateAgain() } else { reader.confirmContinuation() }
                for _ in 0..<100 where reader.translating { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertEqual(engine.routes.count, 2)
                XCTAssertEqual(engine.routes.last?.server, target)
                XCTAssertEqual(engine.routes.last?.force, restart)
                XCTAssertEqual(engine.routes.last?.accepted, !restart)
                XCTAssertNil(reader.pendingTargetServer)
                reader.close()
            }
        }
    }

    @MainActor
    func testPendingProviderChangeIsDiscardedWhenCancelledOrSwitchingVersion() async throws {
        let engine = ReaderEngine(noHandle: .init())
        engine.keyed = true
        engine.translationError = .ProviderChanged(targetServer: false, message: "Change")
        let reader = makeReader(engine)
        await reader.open()
        defer { reader.close() }
        for attempt in 0...1 {
            reader.choose(.bilingual)
            for _ in 0..<100 where reader.translating { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNotNil(reader.pendingTargetServer)
            if attempt == 0 {
                reader.cancelProviderChange()
            } else {
                await reader.switchVersion()
                XCTAssertEqual(reader.document?.contentHash, "v2")
            }
            XCTAssertNil(reader.pendingTargetServer)
            XCTAssertNil(reader.message)
        }
    }

    @MainActor
    func testFailedForceDoesNotBlockRetryAndAutomaticFailuresStaySilent() async throws {
        let engine = ReaderEngine(noHandle: .init())
        engine.keyed = true
        engine.cached = true
        let reader = makeReader(engine)
        await reader.open()
        XCTAssertTrue(reader.translation?.complete == true)
        engine.translationError = .Failed(message: "Unavailable")
        reader.translateAgain()
        for _ in 0..<100 where reader.translating { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotEqual(reader.translation?.complete, true)
        reader.message = nil
        reader.choose(.bilingual, automatic: true)
        for _ in 0..<100 where reader.translating { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(engine.routes.count, 2)
        XCTAssertNil(reader.message)
        reader.close()
    }

    @MainActor
    func testCacheSignaturesInvalidateRolesIndependentlyWithoutRunningRules() async throws {
        let engine = ReaderEngine(noHandle: .init())
        let reader = makeReader(engine)
        engine.cached = true
        let settings = AiSettingsView(translationProvider: aiDefaults.translationProvider, localTranslationEnabled: true, targetLanguage: "English",
                                      glossary: "", syncTranslations: false, translationDailyLimit: 1,
                                      summaryProvider: nil, localSummaryEnabled: false, summaryLanguage: "English", syncSummaries: false,
                                      summaryDailyLimit: 1, rules: [])
        engine.settings = settings
        await reader.open()
        XCTAssertNotNil(reader.translation)
        XCTAssertNotNil(reader.summary)
        engine.cached = false
        var draft = MobileAIDraft(role: .translation, settings: settings)
        draft.glossary = "changed"
        engine.settings = draft.merged(into: settings)
        reader.refreshTranslationCache(.init(language: "English", glossary: "changed", paired: false))
        XCTAssertNil(reader.translation)
        XCTAssertNotNil(reader.summary)
        reader.refreshSummaryCache(.init(language: "English", paired: true))
        XCTAssertNil(reader.summary)
        XCTAssertEqual(engine.ruleRuns, 1)
        XCTAssertTrue(engine.routes.isEmpty)
        reader.close()
    }

    @MainActor
    func testReaderRotationKeepsTranslationAndPosition() async throws {
        let prior = UserDefaults.standard.string(forKey: "reader.translationMode")
        defer { UserDefaults.standard.set(prior, forKey: "reader.translationMode") }
        let engine = RotationEngine(noHandle: .init())
        engine.settings = aiDefaults
        engine.keyed = true
        defer { engine.translationGate.continuation.finish() }
        let reading = MobileReading(item: readerItem, contents: [readerItem])
        let host = UIHostingController(rootView: MobilePanes(initialReading: reading)
            .environment(MobileModel(engine: engine)).environment(MobileLibrary()))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.isHidden = false
        defer { window.isHidden = true }
        parent.addChild(host)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)

        func article(in view: UIView) -> ArticleTextView.ReaderTextView? {
            if let text = view as? ArticleTextView.ReaderTextView { return text }
            for child in view.subviews {
                if let found = article(in: child) { return found }
            }
            return nil
        }
        func resize(_ width: CGFloat, _ height: CGFloat) async throws {
            host.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
        }
        try await resize(390, 844)
        for _ in 0..<100 where article(in: host.view) == nil { try await Task.sleep(for: .milliseconds(20)) }
        let text = try XCTUnwrap(article(in: host.view))
        let coordinator = try XCTUnwrap(text.delegate as? ArticleTextView.Coordinator)
        let session = coordinator.owner.session
        session.choose(.bilingual)
        for _ in 0..<100 where !text.text.contains("Partial") { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(text.text.contains("Partial"))
        text.setContentOffset(CGPoint(x: 0, y: 1800), animated: false)
        let anchor = try XCTUnwrap(coordinator.position())
        let oldMargin = UserDefaults.standard.string(forKey: ReaderPageMargin.storageKey)
        defer { UserDefaults.standard.set(oldMargin, forKey: ReaderPageMargin.storageKey) }
        for margin in ReaderPageMargin.allCases {
            UserDefaults.standard.set(margin.rawValue, forKey: ReaderPageMargin.storageKey)
            try await resize(390, 844)
            XCTAssertEqual(text.textContainerInset.left, margin.compactSideInset)
            XCTAssertEqual(text.textContainerInset.right, margin.compactSideInset)
            XCTAssertEqual(coordinator.position()?.block, anchor.block)
            XCTAssertTrue(text.text.contains("Partial"))
        }
        // Cross both pane boundaries and reflow within the compact tier.
        let sizes: [(CGFloat, CGFloat)] = [(951, 669), (669, 951), (466, 678), (844, 390), (390, 844), (568, 320), (699, 900),
                                           (700, 900), (820, 1180), (1180, 820), (820, 1180)]
        for (w, h) in sizes {
            try await resize(w, h)
            let current = try XCTUnwrap(article(in: host.view))
            XCTAssertTrue(current === text)
            XCTAssertTrue(current.text.contains("Partial"))
            XCTAssertTrue(current.text.contains("Paragraph 0 "))
            XCTAssertEqual(coordinator.position()?.block, anchor.block, "width \(w)")
        }
        engine.translationGate.continuation.finish()
        for _ in 0..<100 where session.translating { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(session.translating)
        XCTAssertEqual(engine.requests, 1)
        XCTAssertEqual(engine.cancellations, 0)
        session.choose(.translation)
        try await resize(390, 844)
        let current = try XCTUnwrap(article(in: host.view))
        XCTAssertTrue(current.text.contains("New"))
        let rendered = try XCTUnwrap(coordinator.article)
        let location = (rendered.text.string as NSString).range(of: "New").location + 1
        let target = try XCTUnwrap(rendered.anchor(at: location))
        XCTAssertEqual(target.offset, 0)
        XCTAssertEqual(target.translationOffset, 1)
        XCTAssertEqual(rendered.location(of: target), location)
        XCTAssertFalse(current.text.contains("Paragraph 0 "))
    }

    @MainActor
    func testSelectionIsSearchableAndFilterableByTag() async throws {
        let id = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let platform = KeychainPlatform(service: "dev.eddy.MobileTests.\(id)")
        defer {
            platform.secretClear()
            try? FileManager.default.removeItem(at: dir)
        }
        let engine = try EddyEngine(dataDir: dir.path, platform: platform, defaultCacheLimit: 64 * 1024 * 1024)
        let note = try await engine.saveSelection(body: "Lighthouse observation\n\nLight over the water.",
                                                  sourceUrl: "https://example.invalid/forum")
        let results = try await engine.searchAll(query: "lighthouse", limit: 20)
        XCTAssertTrue(results.contains { $0.item.id == note.id })
        let tag = try engine.createTag(name: "Field")
        try engine.setItemTag(itemId: note.id, tagId: tag, on: true)
        let query = ItemQueryView(filter: .tag(id: tag), unreadOnly: false, keep: [], limit: 20, offset: 0)
        XCTAssertEqual(try engine.items(query: query).map(\.id), [note.id])
        try engine.renameTag(tagId: tag, name: "Observations")
        XCTAssertEqual(try engine.itemTags(itemId: note.id).tags.first?.name, "Observations")
        try engine.setItemTag(itemId: note.id, tagId: tag, on: false)
        XCTAssertTrue(try engine.items(query: query).isEmpty)
    }

    @MainActor
    func testReturnFromRemoteResumeUsesOnlyLocalSourceOffset() async {
        let engine = RotationEngine(noHandle: .init())
        engine.resume = ResumePointView(blockId: "b40", offset: 7, page: nil, progression: 0.7, updatedAt: 1,
                                        device: "Another device", fromOtherDevice: true, localBlockId: "b2", localOffset: 3)
        let session = makeReader(engine)
        await session.open()
        XCTAssertTrue(session.showRemoteResumeBanner)
        XCTAssertEqual(session.textTarget?.block, "b40")
        session.showRemoteResumeBanner = false
        XCTAssertEqual(session.localPosition?.block, "b2")
        session.thread = ThreadViewOptions(opOnly: true, collapsed: ["b2"])
        session.returnToLocalPosition()
        XCTAssertEqual(session.thread, ThreadViewOptions())
        XCTAssertFalse(session.showRemoteResumeBanner)
        XCTAssertEqual(session.textTarget?.block, "b2")
        XCTAssertEqual(session.textTarget?.offset, 3)
        session.flush()
    }

    @MainActor
    func testThreadFilterKeepsUnrelatedOPBranchAndAnchors() throws {
        func header(_ n: Int, _ depth: UInt8, _ op: Bool) -> BlockView {
            BlockView(id: "h\(n)", quoteDepth: 0, commentDepth: depth,
                      kind: .commentHeader(author: op ? "OP" : "", isOp: op, floor: "#\(n)", time: "21:05", score: nil))
        }
        func body(_ n: Int, _ depth: UInt8) -> BlockView {
            BlockView(id: "p\(n)", quoteDepth: n == 2 ? 1 : 0, commentDepth: depth, kind: .paragraph(runs: [
                RunView(text: "Reply \(n)", style: 0, link: nil, math: false, image: nil)
            ]))
        }
        let blocks = [body(0, 0), header(1, 1, true), body(1, 1), header(2, 2, false), body(2, 2),
                      header(3, 1, false), body(3, 1), header(4, 2, true), body(4, 2)]
        var options = ThreadViewOptions()
        options.toggle("h1")
        let folded = options.project(blocks)
        XCTAssertEqual(folded.entries[1].hiddenReplies, 1)
        XCTAssertEqual(folded.fallback["p2"], "h1")
        options.opOnly = true
        let combined = options.project(blocks)
        var all = ThreadViewOptions()
        all.collapse(blocks, nestedOnly: false)
        XCTAssertEqual(all.collapsed, ["h1", "h3"])
        all.opOnly = true
        all.collapse(blocks, nestedOnly: false)
        XCTAssertEqual(all.collapsed, ["h1", "h4"])
        XCTAssertEqual(combined.entries.map(\.block.id), ["p0", "h1", "h4", "p4"])
        XCTAssertEqual(combined.entries[1].hiddenReplies, 0)
        options = ThreadViewOptions()
        options.collapse(blocks, nestedOnly: true)
        XCTAssertEqual(options.project(blocks).entries.map(\.block.id), ["p0", "h1", "p1", "h2", "h3", "p3", "h4"])
        let engine = RotationEngine(noHandle: .init())
        let style = MobileTextStyle(typography: ReaderTypography(), language: .original, translationRevision: 0)
        let doc = DocumentView(contentHash: "f", origin: .feed, format: .article, sourceUrl: nil, blocks: blocks, pages: [])
        let article = MobileArticleBuilder(engine: engine, item: readerItem, style: style, translation: nil,
                                           illustrations: MobileImageCache()).build(doc)
        XCTAssertTrue(article.text.string.contains("4 REPLIES"))
        XCTAssertTrue(article.text.string.contains("Anonymous"))
        let h = try XCTUnwrap(article.location(of: ReadingTarget(block: "h2")))
        let p = try XCTUnwrap(article.location(of: ReadingTarget(block: "p2")))
        XCTAssertEqual(article.anchor(at: h)?.block, "h2")
        XCTAssertEqual(article.text.attribute(.readerLevel, at: h, effectiveRange: nil) as? Int, 1)
        XCTAssertEqual(article.text.attribute(.readerQuote, at: p, effectiveRange: nil) as? Int, 1)
    }

    @MainActor
    func testFormulaCacheReusesOnlyMatchingStyleAndBoundsTheRaster() throws {
        let tex = String(repeating: "x+", count: 120) + "1"
        let first = ReaderFormula(tex, size: 20, color: .black, display: true)
        let next = ReaderFormula(tex, size: 20, color: .black, display: true)
        let image = try XCTUnwrap(first.image)
        XCTAssertTrue(image === next.image)
        XCTAssertEqual(first.bounds, next.bounds)
        XCTAssertLessThanOrEqual(try XCTUnwrap(image.cgImage).width, 1920)
        XCTAssertLessThanOrEqual(try XCTUnwrap(image.cgImage).height, 768)
        XCTAssertFalse(image === ReaderFormula(tex, size: 20, color: .white, display: true).image)
        XCTAssertFalse(image === ReaderFormula(tex, size: 21, color: .black, display: true).image)
        XCTAssertFalse(image === ReaderFormula(tex, size: 20, color: .black, display: false).image)
    }

    @MainActor
    func testFormulaOffsetsAndTranslatedTable() async throws {
        let engine = RotationEngine(noHandle: .init())
        let text = RunView(text: "🌊", style: 0, link: nil, math: false, image: nil)
        let math = RunView(text: "\\frac{a}{b}", style: 0, link: nil, math: true, image: nil)
        let label = RunView(text: "Frame", style: 0, link: nil, math: false, image: nil)
        let image = TableImageView(src: "https://example.invalid/pic", alt: "Photo", width: 100, height: 100)
        let rows = [TableRowView(cells: [TableCellView(header: true, colspan: 2, rowspan: 1, runs: [label], images: [image])])]
        let blocks = [
            BlockView(id: "p", quoteDepth: 0, commentDepth: 0, kind: .paragraph(runs: [text, math, label])),
            BlockView(id: "m", quoteDepth: 0, commentDepth: 0, kind: .math(tex: "L=\\sum_{i=1}^n w_i L_i")),
            BlockView(id: "t", quoteDepth: 0, commentDepth: 0, kind: .table(rows: rows))
        ]
        let doc = DocumentView(contentHash: "f", origin: .feed, format: .article, sourceUrl: nil, blocks: blocks, pages: [])
        let tr = TranslationView(contentHash: "f", targetLanguage: "zh", segments: ["t#r0c0": "画面"], cached: true, complete: true)
        for mode in [ReadingLanguage.original, .bilingual, .translation] {
            let style = MobileTextStyle(typography: ReaderTypography(), language: mode, translationRevision: 0)
            let article = MobileArticleBuilder(engine: engine, item: readerItem, style: style, translation: tr,
                                               illustrations: MobileImageCache()).build(doc)
            let pos = try XCTUnwrap(article.location(of: ReadingTarget(block: "p", offset: 3)))
            XCTAssertEqual(article.anchor(at: pos)?.offset, 3)
            XCTAssertEqual(article.text.noteText(in: article.blocks[0].range), "🌊$\\frac{a}{b}$Frame")
            XCTAssertEqual((article.text.string as NSString).substring(with: NSRange(location: pos, length: 5)), "Frame")
            for index in [pos - 1, article.blocks[1].range.location] {
                let formula = try XCTUnwrap(article.text.attribute(.attachment, at: index, effectiveRange: nil) as? ReaderFormula)
                XCTAssertGreaterThan(formula.image?.size.height ?? 0, 0)
            }
            let table = try XCTUnwrap(article.text.attribute(.attachment, at: article.blocks[2].range.location, effectiveRange: nil) as? ReaderTable)
            XCTAssertEqual(table.cells[0].title.string, mode == .original ? "Frame" : mode == .translation ? "画面" : "Frame\n画面")
            XCTAssertEqual(table.cells[0].images, [image])
            XCTAssertGreaterThan(table.gridSize.width, 200)
            if mode == .bilingual {
                let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
                let window = UIWindow(windowScene: scene)
                let host = UIViewController()
                window.rootViewController = host
                window.isHidden = false
                defer { window.isHidden = true }
                let view = ArticleTextView.ReaderTextView(usingTextLayoutManager: true)
                view.hasTables = article.hasTables
                view.frame = CGRect(x: 0, y: 0, width: 215, height: 650)
                view.isEditable = false
                view.attributedText = article.text
                host.view.addSubview(view)
                view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                let grid = try XCTUnwrap(view.subviews.compactMap { $0 as? UIScrollView }.first { $0.contentSize == table.gridSize })
                XCTAssertGreaterThan(grid.contentSize.width, grid.bounds.width)
                let cell = try XCTUnwrap(grid.subviews.first { $0.subviews.contains { $0 is UILabel } })
                XCTAssertEqual(cell.subviews.compactMap { ($0 as? UILabel)?.text }.first, "Frame\n画面")
                let photo = try XCTUnwrap(cell.subviews.compactMap { $0 as? UIImageView }.first)
                XCTAssertTrue(photo.isUserInteractionEnabled)
                XCTAssertTrue(photo.gestureRecognizers?.contains { $0 is UITapGestureRecognizer } == true)
            }
        }
    }

    private var readerItem: ItemView {
        ItemView(id: "story", kind: .feed, format: .article, title: "Example", url: "https://example.invalid/story", author: nil,
                 sourceId: nil, sourceTitle: nil, publishedAt: 0, readingState: .unread, read: false, starred: false,
                 progress: 0, finished: false, excerpt: nil, lang: nil, textLen: 1000, seriesId: nil,
                 chapterIndex: nil, chapterLevel: 0, lastReadAt: nil)
    }

    @MainActor
    private func makeReader(_ engine: ReaderEngine, linkOnly: Bool = false) -> ReadingSession {
        engine.settings = aiDefaults
        if !linkOnly { return ReadingSession(engine: engine, item: readerItem, changed: {}) }
        engine.linkOnly = true
        let item = ItemView(id: "story", kind: .feed, format: .article, title: "Only a link",
                            url: "https://example.invalid/article", author: nil, sourceId: "one", sourceTitle: nil,
                            publishedAt: 0, readingState: .unread, read: false, starred: false, progress: 0, finished: false, excerpt: nil,
                            lang: nil, textLen: 0, seriesId: nil, chapterIndex: nil, chapterLevel: 0, lastReadAt: nil)
        return ReadingSession(engine: engine, item: item, changed: {})
    }

    @MainActor
    func testLinkOnlySubscriptionAppliesFullTextWithoutMarkingRead() async {
        let engine = ReaderEngine(noHandle: .init())
        engine.fetchFullText = true
        let reader = makeReader(engine, linkOnly: true)
        await reader.open()
        XCTAssertTrue(reader.hasText)
        XCTAssertTrue(reader.emptyFeedVersion)
        XCTAssertEqual(reader.fullTextAction, .refresh)
        XCTAssertFalse(reader.canRecoverFullText)
        XCTAssertNil(reader.failure)
        XCTAssertEqual(reader.document?.origin, .extracted)
        XCTAssertEqual(engine.ruleRuns, 1)
        XCTAssertEqual(engine.manualFetches, 0)
        XCTAssertEqual(engine.readWrites, 0)
        reader.close()
    }

    @MainActor
    func testLinkOnlyFullTextButtonRefreshesWithoutLosingTheArticleOrPosition() async throws {
        for cached in [false, true] {
            let engine = ReaderEngine(noHandle: .init())
            engine.opensExtracted = cached
            engine.fetchFullText = !cached
            let reader = makeReader(engine, linkOnly: true)
            await reader.open()
            XCTAssertEqual(reader.fullTextAction, .refresh)
            let dock = ReaderDockLayout(width: 390, hasContents: true, hasText: reader.hasText,
                                        fullText: reader.fullTextAction != nil, hasSummary: false)
            XCTAssertTrue(dock.fullText)
            reader.jump(to: "first")
            let position = try XCTUnwrap(reader.textTarget?.token)
            for offline in [false, true] {
                engine.failFetch = offline
                await reader.switchVersion()
                XCTAssertEqual(reader.message != nil, offline)
                XCTAssertEqual(reader.document?.contentHash, "v2")
                XCTAssertEqual(reader.fullTextAction, .refresh)
                XCTAssertEqual(reader.textTarget?.token, position)
                XCTAssertFalse(reader.switching)
                XCTAssertFalse(reader.canRecoverFullText)
            }
            XCTAssertEqual(engine.feedSwitches, 0)
            XCTAssertEqual(engine.manualFetches, 2)
            reader.close()
        }
    }

    @MainActor
    func testAutomaticFullTextStillTogglesWhenTheFeedHasContent() async {
        let engine = ReaderEngine(noHandle: .init())
        engine.fetchFullText = true
        let reader = makeReader(engine)
        await reader.open()
        XCTAssertEqual(reader.fullTextAction, .showFeed)
        await reader.switchVersion()
        XCTAssertEqual(engine.feedSwitches, 1)
        XCTAssertEqual(reader.document?.origin, .feed)
        XCTAssertEqual(reader.fullTextAction, .showFullText)
        await reader.switchVersion()
        XCTAssertEqual(reader.document?.origin, .extracted)
        XCTAssertEqual(reader.fullTextAction, .showFeed)
        reader.close()
    }

    @MainActor
    func testReaderReconcilesBackgroundDownloadAndTranslatesTheFinalVersion() async throws {
        for linkOnly in [false, true] {
            let engine = ReaderEngine(noHandle: .init())
            let reader = makeReader(engine, linkOnly: linkOnly)
            engine.keyed = true
            engine.cached = true
            engine.backgroundFinished = true
            engine.autoTranslate = true
            await reader.open()
            XCTAssertEqual(engine.shown, linkOnly ? nil : "v1")
            XCTAssertEqual(reader.document?.contentHash, "v2")
            XCTAssertEqual(reader.fullTextAction, linkOnly ? .refresh : .showFeed)
            XCTAssertEqual(reader.language, reader.preferred)
            for _ in 0..<100 where reader.translating { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(reader.translation?.contentHash, "v2")
            XCTAssertEqual(reader.translation?.segments["first"], "New")
            XCTAssertEqual(engine.manualFetches, 0)
            reader.close()
        }
    }

    @MainActor
    func testEmptyFeedRespectsNeverAndCanRecoverAfterRuleChange() async {
        let engine = ReaderEngine(noHandle: .init())
        let reader = makeReader(engine, linkOnly: true)
        await reader.open()
        XCTAssertTrue(reader.canRecoverFullText)
        XCTAssertEqual(reader.readingState, .unread)
        XCTAssertEqual(engine.ruleRuns, 1)
        XCTAssertNil(reader.failure)
        XCTAssertEqual(engine.manualFetches, 0)
        engine.fetchFullText = true
        engine.keyed = true
        engine.autoTranslate = true
        await reader.applyRules()
        XCTAssertTrue(reader.hasText)
        XCTAssertEqual(reader.language, reader.preferred)
        XCTAssertEqual(reader.readingState, .unread)
        XCTAssertEqual(engine.readWrites, 0)
        reader.close()
    }

    @MainActor
    func testEmptyAndMissingFeedCanRetryOfflineWithoutPrematureRead() async {
        for missing in [false, true] {
            let engine = ReaderEngine(noHandle: .init())
            let reader = makeReader(engine, linkOnly: true)
            engine.missing = missing
            engine.fetchFullText = true
            engine.failFetch = true
            await reader.open()
            XCTAssertTrue(reader.canRecoverFullText)
            XCTAssertNotNil(reader.failure)
            engine.fetchFullText = false
            await reader.loadFullText()
            XCTAssertEqual(engine.readWrites, 0)
            XCTAssertFalse(reader.switching)
            engine.failFetch = false
            await reader.loadFullText()
            XCTAssertTrue(reader.hasText)
            XCTAssertNil(reader.failure)
            XCTAssertEqual(reader.fullTextAction, .refresh)
            XCTAssertEqual(engine.readWrites, 0)
            XCTAssertEqual(engine.manualFetches, 2)
            reader.close()
        }
    }

    @MainActor
    func testComfortIsReaderOnlyAndPreservesAutoPreference() {
        XCTAssertEqual(ReaderAppearance(rawValue: "system"), .auto)
        XCTAssertNil(ReaderAppearance.auto.scheme)
        XCTAssertEqual(ReaderAppearance.auto.palette, .standard)
        XCTAssertEqual(ReaderAppearance.comfort.scheme, .light)
        XCTAssertEqual(ReaderAppearance.comfort.palette, .comfort)
        XCTAssertEqual(ReaderAppearance.comfort.palette(for: .dark), .comfortDark)
        XCTAssertEqual(ReaderAppearance.comfort.palette(for: .light), .comfort)
        XCTAssertEqual(ReaderAppearance.auto.palette(for: .dark), .standard)
        XCTAssertNil(MobileAppearance(rawValue: ReaderAppearance.comfort.rawValue))
    }

    @MainActor
    func testComfortTextContrast() {
        func luminance(_ color: UIColor) -> CGFloat {
            func linear(_ value: CGFloat) -> CGFloat {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            XCTAssertTrue(color.getRed(&r, green: &g, blue: &b, alpha: &a))
            XCTAssertEqual(a, 1)
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        for palette in [ReaderPalette.comfort, .comfortDark] {
            let paper = luminance(palette.page)
            func contrast(_ ink: UIColor) -> CGFloat { (paper + 0.05) / (luminance(ink) + 0.05) }
            XCTAssertGreaterThanOrEqual(contrast(palette.ink), 7)
            XCTAssertGreaterThanOrEqual(contrast(palette.secondary), 4.5)
            XCTAssertGreaterThanOrEqual(contrast(palette.accent), 4.5)
            for color in [palette.muted, palette.codeBackground, palette.keyword, palette.literal, palette.highlight] {
                XCTAssertEqual(color.cgColor.alpha, 1)
            }
        }
    }

    @MainActor
    func testComfortRecolorsArticleWithoutMovingReadingAnchor() throws {
        let engine = ReaderEngine(noHandle: .init())
        let run = RunView(text: "🌊Eddy晨光", style: 0, link: nil, math: false, image: nil)
        let block = BlockView(id: "start", quoteDepth: 0, commentDepth: 0, kind: .paragraph(runs: [run]))
        let doc = DocumentView(contentHash: "v1", origin: .feed, format: .article, sourceUrl: nil, blocks: [block], pages: [])
        func render(_ palette: ReaderPalette) -> ReaderArticle {
            let style = MobileTextStyle(typography: ReaderTypography(), language: .original,
                                        translationRevision: 0, palette: palette)
            return MobileArticleBuilder(engine: engine, item: readerItem, style: style, translation: nil,
                                        illustrations: MobileImageCache()).build(doc)
        }
        let original = render(.standard)
        let comfort = render(.comfort)
        let range = try XCTUnwrap(original.text.string.range(of: "晨光"))
        let location = NSRange(range, in: original.text.string).location
        let anchor = try XCTUnwrap(original.anchor(at: location))
        XCTAssertEqual(anchor.offset, "🌊Eddy".utf16.count)
        XCTAssertEqual(comfort.text.string, original.text.string)
        XCTAssertEqual(comfort.location(of: anchor), location)
        XCTAssertEqual(comfort.text.attribute(.foregroundColor, at: location, effectiveRange: nil) as? UIColor,
                       ReaderPalette.comfort.ink)
    }

    @MainActor
    func testSingleScreenArticleReportsImmediatelyAndOnlyOnce() async {
        let reader = makeReader(ReaderEngine(noHandle: .init()))
        await reader.open()
        reader.updateViewport(offset: 0, limit: 0)
        reader.reportInitialViewport()
        await reader.writing?.value
        XCTAssertEqual(reader.readingState, .read)
        reader.readingState = .unread
        reader.reportInitialViewport()
        await reader.writing?.value
        XCTAssertEqual(reader.readingState, .unread)
        reader.close()
    }

    @MainActor
    func testReaderOnlyFinishesAfterReportingTheEnd() async {
        let reader = makeReader(ReaderEngine(noHandle: .init()))
        await reader.open()
        XCTAssertEqual(reader.readingState, .unread)
        reader.updateViewport(offset: 2, limit: 2400)
        reader.report(block: "first", offset: 1)
        reader.setVisible(false)
        await reader.writing?.value
        XCTAssertEqual(reader.readingState, .reading)
        reader.setVisible(true)
        reader.updateViewport(offset: 2400, limit: 2400)
        reader.report(block: "first", offset: 10)
        await reader.writing?.value
        XCTAssertTrue(reader.finished)
        reader.updateViewport(offset: 0, limit: 2400)
        XCTAssertTrue(reader.finished)
        reader.close()
    }

    @MainActor
    func testReaderResizeAloneCannotChangeCompletion() {
        let reader = makeReader(ReaderEngine(noHandle: .init()))
        XCTAssertEqual(reader.readingState, .unread)
        XCTAssertFalse(reader.finished)
        reader.updateViewport(offset: 890, limit: 860)
        XCTAssertTrue(reader.atTextEnd)
        XCTAssertFalse(reader.finished)
        reader.updateViewport(offset: 430, limit: 860)
        XCTAssertEqual(reader.progress, 0.5)
        XCTAssertFalse(reader.finished)
        reader.updateViewport(offset: -50, limit: 0)
        XCTAssertTrue(reader.atTextEnd)
        XCTAssertFalse(reader.finished)
        reader.updateViewport(offset: 0, limit: 860)
        XCTAssertFalse(reader.finished)
        XCTAssertFalse(reader.atTextEnd)
    }

    @MainActor
    func testReaderKeepsFullTextFetchAcrossPaneChanges() async throws {
        let engine = ReaderEngine(noHandle: .init())
        let reader = makeReader(engine)
        engine.fetchFullText = true
        let gate = AsyncStream<Void>.makeStream()
        engine.releaseFetch = gate.stream
        defer { gate.continuation.finish(); reader.close() }
        let first = Task { await reader.open() }
        for _ in 0..<100 where !reader.switching { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(reader.switching)
        XCTAssertEqual(reader.document?.origin, .feed)
        reader.close()
        first.cancel()
        gate.continuation.finish()
        await first.value
        engine.fetchFullText = false
        await reader.open()
        XCTAssertFalse(reader.switching)
        XCTAssertEqual(reader.document?.origin, .extracted)
    }

    @MainActor
    func testReaderRespondsToAISetupAndKeepsCachedResultsWithoutKeys() async throws {
        let engine = ReaderEngine(noHandle: .init())
        let reader = makeReader(engine)
        await reader.open()
        defer { reader.close() }
        XCTAssertFalse(reader.canTranslate)
        XCTAssertFalse(reader.canSummarize)

        var draft = MobileAIDraft(role: .summary, settings: aiDefaults)
        draft.localEnabled = true
        draft.baseURL = "https://summary.example.invalid/v1"
        draft.model = "summary"
        engine.settings = draft.merged(into: aiDefaults)
        engine.keyed = true
        reader.refreshAI()
        XCTAssertTrue(reader.canTranslate)
        XCTAssertTrue(reader.canSummarize)
        reader.choose(.bilingual)
        reader.summarize()
        for _ in 0..<100 where reader.summarizing || reader.translating {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(reader.translation?.segments["first"], "New")
        XCTAssertEqual(reader.summary?.tldr, "New summary")
        reader.summarize(force: true)
        for _ in 0..<100 where reader.summarizing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(reader.summaryFailure)
        XCTAssertEqual(reader.summary?.tldr, "New summary")

        engine.cached = true
        var translation = MobileAIDraft(role: .translation, settings: aiDefaults)
        translation.language = "French"
        engine.settings = translation.merged(into: try XCTUnwrap(engine.settings))
        reader.refreshAI(role: .translation)
        XCTAssertNil(reader.translation)
        XCTAssertEqual(reader.language, .original)
        XCTAssertEqual(reader.summary?.tldr, "New summary")
        engine.keyed = false
        reader.refreshAI()
        reader.choose(.translation)
        reader.summarize()
        XCTAssertEqual(reader.language, .translation)
        XCTAssertFalse(reader.translating)
        XCTAssertFalse(reader.summarizing)
        XCTAssertEqual(reader.translation?.segments["first"], "Saved")
        XCTAssertEqual(reader.summary?.tldr, "Saved summary")
    }
}

extension MobileTests {
    @MainActor
    func testReaderAndListControlsHandOffWithoutOverlap() {
        let progress = stride(from: CGFloat(0), through: 1, by: 0.01).map { $0 }
        for distance in progress + progress.reversed() {
            let reader = PaneControlTransition.reveal(.reader, at: distance)
            let list = PaneControlTransition.reveal(.list, at: distance)
            XCTAssertTrue(reader == 0 || list == 0)
            XCTAssertTrue((0...1).contains(reader) && (0...1).contains(list))
        }
        XCTAssertEqual(PaneControlTransition.reveal(.reader, at: 0), 1)
        XCTAssertEqual(PaneControlTransition.reveal(.list, at: 1), 1)
        XCTAssertGreaterThan(PaneControlTransition.reveal(.reader, at: 0.18), 0)
        XCTAssertLessThan(PaneControlTransition.reveal(.list, at: 0.72), 1)
    }

    func testMarkAllAndFilterNeverOverlapEvenWhenReversing() {
        let phases = stride(from: CGFloat(0), through: 1, by: 0.01).map { $0 }
        for phase in phases + phases.reversed() {
            let motion = MarkAllTransition(phase: phase, hasPicker: true)
            XCTAssertTrue(motion.expansion == 0 || motion.pickerVisibility == 0)
            XCTAssertTrue((0...1).contains(motion.expansion))
            XCTAssertTrue((0...1).contains(motion.pickerVisibility))
        }
        XCTAssertEqual(MarkAllTransition(phase: 0, hasPicker: true).pickerVisibility, 1)
        XCTAssertEqual(MarkAllTransition(phase: 1, hasPicker: true).expansion, 1)
        XCTAssertGreaterThan(MarkAllTransition(phase: 0.15, hasPicker: true).pickerVisibility, 0)
        XCTAssertGreaterThan(MarkAllTransition(phase: 0.15, hasPicker: false).expansion, 0)
    }

    func testReaderDockKeepsTouchTargetsAndFoldsUnavailableActions() {
        for width: CGFloat in [240, 280, 320, 375, 402, 430, 744, 1024] {
            for feed in [true, false] {
                let layout = ReaderDockLayout(width: width, hasContents: true, hasText: true,
                                              fullText: feed, hasSummary: false)
                XCTAssertLessThanOrEqual(layout.expandedWidth, width - ReaderDockLayout.margin * 2)
                XCTAssertGreaterThanOrEqual(layout.step, 44)
                XCTAssertEqual(layout.expandedWidth - 2 * ReaderDockLayout.padding,
                               3 * layout.step + layout.toolsWidth, accuracy: 0.001)
                XCTAssertEqual(layout.fullText || layout.overflowFullText, feed)
                if width >= 320 {
                    XCTAssertTrue(layout.translate && layout.summary)
                    XCTAssertEqual(layout.fullText, feed)
                    XCTAssertEqual(layout.toolsWidth, layout.step * (feed ? 3 : 2), accuracy: 0.001)
                }
            }
        }
        let pdf = ReaderDockLayout(width: 402, hasContents: true, hasText: false,
                                   fullText: false, hasSummary: false)
        XCTAssertEqual(pdf.toolsWidth, 0)
    }
}

extension MobileTests {
    func testMarkAllReadOnlyTargetsTheDisplayedSubscriptionList() {
        var panes = PaneBrowsing()
        XCTAssertEqual(panes.markAllReadFilter(starred: false), .articles(.all))
        XCTAssertEqual(panes.markAllReadFilter(starred: true), .articles(.starred))
        panes.choose(.unread, sources: [])
        XCTAssertEqual(panes.markAllReadFilter(starred: true), .articles(.all))
        panes.choose(.starred, sources: [])
        XCTAssertEqual(panes.markAllReadFilter(starred: false), .articles(.starred))
        panes.choose(.feed("journal"), sources: [])
        XCTAssertEqual(panes.markAllReadFilter(starred: false), .articles(.source(id: "journal")))
        XCTAssertEqual(panes.markAllReadFilter(starred: true), .starredFeed("journal"))
        panes.choose(.folder("Design"), sources: [])
        XCTAssertEqual(panes.markAllReadFilter(starred: false), .articles(.category(name: "Design")))
        XCTAssertEqual(panes.markAllReadFilter(starred: true), .starredFolder("Design"))

        panes.switchMode(.library)
        XCTAssertEqual(panes.markAllReadFilter(starred: true), .articles(.category(name: "Design")))
        panes.choose(.subscriptions, sources: [])
        XCTAssertEqual(panes.markAllReadFilter(starred: false), .articles(.all))
        for scope in [PaneScope.all, .reading, .books, .saved] {
            panes.choose(scope, sources: [])
            XCTAssertNil(panes.markAllReadFilter(starred: false))
        }
        panes.switchMode(.gallery)
        panes.choose(.folder("Design"), sources: [])
        XCTAssertNil(panes.markAllReadFilter(starred: false))
    }

    private final class MarkAllEngine: EddyEngine, @unchecked Sendable {
        override func aiSettings() throws -> AiSettingsView { throw URLError(.notConnectedToInternet) }
        var unread: UInt32 = 2
        var overviewFails = false
        var mode: EngineMode = .unconfigured
        var refreshRequested: XCTestExpectation?
        var counted: MobileMarkAllRequest?
        var marked: MobileMarkAllRequest?
        var stars: [ItemView] = []
        var reads: [String] = []

        override func setSyncListener(listener: SyncListener?) {}
        override func unreadFeedCount(filter: ItemFilterView, until: Int64) throws -> UInt32 {
            counted = .list(filter: filter, count: unread, until: until)
            return unread
        }
        override func markAllRead(filter: ItemFilterView, until: Int64) async throws -> UInt32 {
            marked = .list(filter: filter, count: unread, until: until)
            return unread
        }
        override func overview() throws -> OverviewView {
            XCTAssertFalse(Thread.isMainThread)
            if overviewFails { throw URLError(.cannotOpenFile) }
            let status = StatusView(mode: mode, account: nil, lastRefresh: nil, lastError: nil,
                                    serverOnline: false, pendingUploads: 0, rejectedUploads: 0, offlineRefresh: false, sync: nil)
            return OverviewView(status: status, sources: [], stats: [], series: [], collection: [], tags: [],
                                galleryFolders: [], continueReading: 0)
        }
        override func refresh() async throws -> RefreshSummaryView {
            refreshRequested?.fulfill()
            throw URLError(.notConnectedToInternet)
        }
        override func itemCount(query: ItemQueryView) throws -> UInt32 { 0 }
        override func items(query: ItemQueryView) throws -> [ItemView] {
            query.filter == .starred && query.readingState == .unread ? stars : []
        }
        override func markRead(itemIds: [String]) throws {
            reads.append(contentsOf: itemIds)
        }
    }

    @MainActor
    func testCoverDefersPendingReloadAndCoalescesFinalProgress() async throws {
        let model = MobileModel(engine: MarkAllEngine(noHandle: .init()))
        model.changed()
        model.deferPendingReload()
        model.readerChanged()
        try await Task.sleep(for: .milliseconds(265))
        XCTAssertEqual(model.articleRevision, 0)
        for _ in 0..<50 where model.articleRevision == 0 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.articleRevision, 1)
    }

    @MainActor
    func testInitialSnapshotDoesNotRestartTheArticleQuery() async {
        let engine = MarkAllEngine(noHandle: .init())
        let model = MobileModel(engine: engine)
        model.setActive(true)
        await model.reload(initial: true)
        XCTAssertEqual(model.revision, 1)
        XCTAssertEqual(model.articleRevision, 0)
        XCTAssertNotNil(model.status)
        await model.reload()
        XCTAssertEqual(model.articleRevision, 1)
    }

    @MainActor
    func testActivationBeforeFirstSnapshotStillRefreshesAnOldLibrary() async {
        let engine = MarkAllEngine(noHandle: .init())
        engine.mode = .standalone
        let refresh = expectation(description: "Refresh when status arrives")
        engine.refreshRequested = refresh
        let model = MobileModel(engine: engine)
        model.setActive(true)
        await model.reload(initial: true)
        await fulfillment(of: [refresh], timeout: 2)
        XCTAssertNil(model.message)
    }

    @MainActor
    func testFailedInitialSnapshotCanRetryWithoutShowingAnEmptyLibrary() async {
        let engine = MarkAllEngine(noHandle: .init())
        let model = MobileModel(engine: engine)
        engine.overviewFails = true
        await model.reload(initial: true)
        XCTAssertTrue(model.libraryFailed)
        XCTAssertNil(model.status)
        engine.overviewFails = false
        await model.reload()
        XCTAssertFalse(model.libraryFailed)
        XCTAssertNotNil(model.status)
        XCTAssertEqual(model.articleRevision, 1)
    }

    func testPaneDragClampsToAdjacentPanesAndReverses() {
        let drag = PaneDrag()
        let list = PaneTrack(drag: drag, place: .list, width: 400, sidebar: 300, canRead: true)
        let reader = PaneTrack(drag: drag, place: .reader, width: 400, sidebar: 300, canRead: true)
        let side = PaneTrack(drag: drag, place: .sidebar, width: 400, sidebar: 300, canRead: true)
        let drawer = PaneTrack(drag: drag, place: .list, width: 600, canRead: true)
        let empty = PaneTrack(drag: drag, place: .list, width: 400, sidebar: 300, canRead: false)
        drag.distance = 150
        XCTAssertEqual(list.side, 0.5)
        XCTAssertEqual(list.cover, 1)
        XCTAssertEqual(reader.cover, 0.375)
        XCTAssertEqual(drawer.offset, 0)
        drag.distance = 800
        XCTAssertEqual(reader.offset, 0)
        XCTAssertEqual(list.offset, 300)
        drag.distance = -300
        XCTAssertEqual(list.cover, 0.25)
        XCTAssertEqual(drawer.cover, 0.5)
        XCTAssertEqual(empty.offset, 0)
        drag.distance = -800
        XCTAssertEqual(side.offset, 0)
        XCTAssertEqual(list.offset, -400)
        drag.distance = 0
        XCTAssertEqual(list.offset, 0)
        XCTAssertEqual(reader.cover, 0)
        XCTAssertEqual(side.side, 1)
    }

    @MainActor
    func testStarredInAFeedDoesNotMarkOtherFeedsOrNewArrivals() async throws {
        func story(_ id: String, _ source: String) -> ItemView {
            ItemView(id: id, kind: .feed, format: .article, title: id, url: nil, author: nil,
                     sourceId: source, sourceTitle: nil, publishedAt: 0, readingState: .unread, read: false, starred: true,
                     progress: 0, finished: false, excerpt: nil, lang: nil, textLen: 0, seriesId: nil,
                     chapterIndex: nil, chapterLevel: 0, lastReadAt: nil)
        }
        let engine = MarkAllEngine(noHandle: .init())
        engine.stars = [story("1", "journal"), story("2", "news")]
        let model = MobileModel(engine: engine)
        let request = try XCTUnwrap(model.prepareMarkAllRead(.starredFeed("journal")))
        XCTAssertEqual(request.count, 1)
        engine.stars.append(story("3", "journal"))
        let success = await model.markAllRead(request)
        XCTAssertTrue(success)
        XCTAssertEqual(engine.reads, ["1"])
        XCTAssertNil(engine.marked)
    }

    @MainActor
    func testMarkAllReadKeepsTheInitialCutoffUntilConfirmation() async throws {
        let engine = MarkAllEngine(noHandle: .init())
        let model = MobileModel(engine: engine)
        let request = try XCTUnwrap(model.prepareMarkAllRead(.articles(.category(name: "Design"))))
        guard case .list(.category(name: "Design"), _, _) = request else { return XCTFail() }
        XCTAssertEqual(request.count, 2)
        XCTAssertEqual(engine.counted, request)
        XCTAssertNil(engine.marked)
        try await Task.sleep(for: .milliseconds(5))
        let success = await model.markAllRead(request)
        XCTAssertTrue(success)
        XCTAssertEqual(engine.marked, request)
        XCTAssertEqual(model.revision, 1)

        engine.unread = 0
        XCTAssertNil(model.prepareMarkAllRead(.articles(.all)))
        XCTAssertNotNil(model.message)
    }
}

extension MobileTests {
    @MainActor
    func testRetiringAndSigningOutReleaseEngineWithModelStillMounted() async throws {
        for erase in [false, true] {
            let model = MobileModel(engine: AccountEngine(noHandle: .init()))
            let released = { [weak engine = model.engine] in engine == nil }
            model.changed()
            let loading = Task { await model.feedIcons.icon(for: "slow") }
            try await Task.sleep(for: .milliseconds(10))
            if erase {
                let result = try await model.signOut(discardUnsent: true)
                XCTAssertTrue(result.erased)
            } else {
                _ = model.retireForSwitch()
            }
            XCTAssertTrue(model.erased)
            XCTAssertNil(model.engine)
            for _ in 0..<10 where !released() { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertTrue(released())
            let cancelled = await loading.value
            XCTAssertNil(cancelled)
            let icon = await model.feedIcons.icon(for: "retired")
            XCTAssertNil(icon)
        }
    }

    @MainActor
    func testPairingLinkChoicesRespectPairingAndSingleDirectoryMode() throws {
        let link = try XCTUnwrap(EddyPairingLink(string: "eddy://pair?url=https://eddy.example.com&code=TEST"))
        for paired in [false, true] {
            for single in [false, true] {
                let prompt = MobilePairingPrompt(link: link, profileID: "test", paired: paired, singleDirectory: single)
                XCTAssertEqual(prompt.canPairCurrent, !paired)
                XCTAssertEqual(prompt.canAdd, !single)
                XCTAssertTrue(prompt.message.contains(link.serverURL))
                XCTAssertFalse(prompt.message.contains(link.code))
                if paired && single {
                    XCTAssertEqual(prompt.title, "Disconnect from the current server before pairing a different server.")
                } else {
                    XCTAssertEqual(prompt.title, paired ? "Add and pair eddy.example.com?" : "Pair with eddy.example.com?")
                }
            }
        }
        let add = MobilePairingPrompt(link: link, profileID: "test", paired: false, singleDirectory: false, addOnly: true)
        XCTAssertFalse(add.canPairCurrent)
        XCTAssertTrue(add.canAdd)
    }

    @MainActor
    func testReceiveOpenURLQueuesOnlyValidPairingLinksUntilReady() async throws {
        let id = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer { try? FileManager.default.removeItem(at: dir) }
        let profiles = EddyProfileStore(rootDirectory: dir, baseKeychainService: "dev.eddy.MobileTests.\(id)")
        let library = MobileLibrary(profileStore: profiles)
        library.receiveOpenURL(try XCTUnwrap(URL(string: "https://example.com")))
        library.receiveOpenURL(try XCTUnwrap(URL(string: "eddy://pair?code=TEST")))
        XCTAssertNil(library.pendingPairingLink)
        let url = try XCTUnwrap(URL(string: "eddy://pair?url=http%3A%2F%2F192.168.1.20%3A8788&code=TEST"))
        library.receiveOpenURL(url)
        XCTAssertEqual(library.pendingPairingLink, EddyPairingLink(url: url))
        XCTAssertNil(library.pairingPrompt)
        library.receiveOpenURL(try XCTUnwrap(URL(string: "eddy://pair?url=https://other.example.com&code=NEW")))
        for _ in 0..<100 where library.model?.status == nil { try await Task.sleep(for: .milliseconds(20)) }
        let prompt = try XCTUnwrap(library.pairingPrompt)
        XCTAssertEqual(prompt.link.serverURL, "http://192.168.1.20:8788")
        XCTAssertTrue(prompt.canPairCurrent && prompt.canAdd)
        library.dismissPairing()
        XCTAssertNil(library.pendingPairingLink)
        XCTAssertEqual(profiles.profiles.count, 1)
        XCTAssertEqual(library.model?.status?.mode, .unconfigured)
    }

    @MainActor
    func testFailedQRPairingRollsBackOnlyTheNewLibrary() async throws {
        let id = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer { try? FileManager.default.removeItem(at: dir) }
        let profiles = EddyProfileStore(rootDirectory: dir, baseKeychainService: "dev.eddy.MobileTests.\(id)")
        let previous = try profiles.addProfile(name: "Keep", activate: true)
        let original = profiles.profiles
        let library = MobileLibrary(profileStore: profiles)
        for _ in 0..<100 where library.model?.status == nil { try await Task.sleep(for: .milliseconds(20)) }
        let note = try await library.model?.engine?.saveSelection(body: "Keep this page", sourceUrl: nil)
        let noteID = try XCTUnwrap(note?.id)
        // Closed loopback port: exercise the real engine failure without touching a server.
        let link = try XCTUnwrap(EddyPairingLink(string: "eddy://pair?url=http://127.0.0.1:1&code=EXPIRED"))
        library.requestPairing(link)
        let prompt = try XCTUnwrap(library.pairingPrompt)
        library.dismissPairing()
        await library.pair(prompt, newLibrary: true)
        XCTAssertFalse(library.pairingInProgress)
        XCTAssertTrue(library.pairingResult?.contains("Couldn’t pair") == true)
        XCTAssertEqual(profiles.profiles, original)
        XCTAssertEqual(library.profiles, original)
        XCTAssertEqual(profiles.activeProfile, previous)
        XCTAssertEqual(library.model?.profileID, previous.id)
        XCTAssertNotNil(try library.model?.engine?.item(id: noteID))
        let folders = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("profiles").path)
        XCTAssertEqual(folders, [previous.id])
        XCTAssertNil(library.model?.retryPairingURL)

        library.pairingResult = nil
        for _ in 0..<100 where library.model?.status == nil { try await Task.sleep(for: .milliseconds(20)) }
        await library.pair(prompt, newLibrary: false)
        XCTAssertEqual(library.model?.retryPairingURL, link.serverURL)
        XCTAssertEqual(profiles.profiles, original)
        XCTAssertNotNil(try library.model?.engine?.item(id: noteID))
    }

    @MainActor
    func testProfileSwitchKeepsLibrariesSeparateAndDoesNotWaitForUnrelatedEngine() async throws {
        let id = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer { try? FileManager.default.removeItem(at: dir) }
        let profiles = EddyProfileStore(rootDirectory: dir, baseKeychainService: "dev.eddy.MobileTests.\(id)")
        let library = MobileLibrary(profileStore: profiles)
        for _ in 0..<100 where library.model?.status == nil { try await Task.sleep(for: .milliseconds(20)) }
        let first = try XCTUnwrap(library.model)
        let note = try await first.engine?.saveSelection(body: "Only in the first library", sourceUrl: nil)
        let noteID = try XCTUnwrap(note?.id)
        let start = ContinuousClock.now
        do {
            let held = try XCTUnwrap(first.engine)
            try await library.addProfileAndSwitch(name: "Travel")
            XCTAssertTrue(first.erased)
            XCTAssertTrue(first.retiredEngine === held)
            XCTAssertLessThan(start.duration(to: .now), .seconds(2))
        }
        let second = try XCTUnwrap(library.model)
        XCTAssertNil(try second.engine?.item(id: noteID))
        XCTAssertEqual(library.activeProfile.displayName, "Travel")
        try library.renameProfile(id: second.profileID, name: "Books")
        library.syncMetadata(for: second.profileID, serverURL: "https://eddy.example.invalid:8443/path")
        XCTAssertEqual(library.activeProfile.displayName, "Books")
        XCTAssertEqual(library.activeProfile.serverHost, "eddy.example.invalid:8443")
        try await library.switchProfile(to: first.profileID)
        XCTAssertNotNil(try library.model?.engine?.item(id: noteID))
        XCTAssertEqual(library.profiles.count, 2)
        do {
            try await library.removeInactiveProfile(id: first.profileID)
            XCTFail("The active library requires the sign-out flow.")
        } catch is CancellationError {}
        try await library.removeInactiveProfile(id: second.profileID)
        XCTAssertEqual(library.profiles.map(\.id), [first.profileID])
    }

    @MainActor
    func testEraseOnlyRemovesActiveLibraryAndMountsRemainingProfile() async throws {
        let id = UUID().uuidString
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer { try? FileManager.default.removeItem(at: dir) }
        let profiles = EddyProfileStore(rootDirectory: dir, baseKeychainService: "dev.eddy.MobileTests.\(id)")
        let other = try profiles.addProfile(name: "Keep")
        let library = MobileLibrary(profileStore: profiles)
        for _ in 0..<100 where library.model?.status == nil { try await Task.sleep(for: .milliseconds(20)) }
        let first = try XCTUnwrap(library.model)
        let result = try await library.eraseActiveProfile(discardUnsent: false)
        XCTAssertTrue(result.erased)
        XCTAssertNil(first.retiredEngine)
        XCTAssertEqual(library.activeProfile, other)
        XCTAssertEqual(library.profiles, [other])
        XCTAssertEqual(library.model?.profileID, other.id)
        XCTAssertFalse(library.failed)
        XCTAssertNotNil(library.model?.engine)
    }

    func testRoleTogglesRetainProviderAndKeyWhileLimitsAreOptional() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = try EddyEngine(dataDir: dir.path, platform: FailingKeychain(), defaultCacheLimit: 64 * 1024 * 1024)
        let defaults = try engine.aiSettings()
        for role in [AiRoleView.translation, .summary] {
            var draft = MobileAIDraft(role: role, settings: defaults)
            XCTAssertFalse(draft.localEnabled)
            XCTAssertNil(draft.dailyLimit)
            draft.dailyLimitEnabled = true
            XCTAssertEqual(draft.dailyLimit, 100)
            draft.dailyLimitValue = 0
            draft.localEnabled = true
            draft.baseURL = "https://example.invalid/v1"
            draft.model = "example"
            try draft.commit(to: engine, removeKey: false, newKey: UUID().uuidString, reuseKey: false)
            var saved = MobileAIDraft(role: role, settings: try engine.aiSettings())
            XCTAssertEqual(saved.dailyLimit, 0)
            saved.localEnabled = false
            saved.dailyLimitEnabled = false
            saved.model = "hidden"
            try saved.commit(to: engine, removeKey: true, newKey: nil, reuseKey: false)
            let off = MobileAIDraft(role: role, settings: try engine.aiSettings())
            XCTAssertFalse(off.localEnabled)
            XCTAssertNil(off.dailyLimit)
            XCTAssertEqual(off.provider, draft.provider)
            XCTAssertTrue(engine.hasAiRoleKey(role: role))
        }
    }

    func testLanguagePickerNeverCommitsSentinel() {
        var draft = MobileAIDraft(role: .translation, settings: aiDefaults)
        XCTAssertEqual(AiLanguagePreset.common.count, 8)
        draft.languageChoice = AiLanguagePreset.otherValue
        XCTAssertNotNil(draft.problem)
        draft.customLanguage = AiLanguagePreset.otherValue
        XCTAssertNotNil(draft.problem)
        XCTAssertEqual(draft.merged(into: aiDefaults).targetLanguage, aiDefaults.targetLanguage)
        draft.customLanguage = " Italian "
        XCTAssertEqual(draft.merged(into: aiDefaults).targetLanguage, "Italian")
        draft.languageChoice = "日本語"
        XCTAssertEqual(draft.merged(into: aiDefaults).targetLanguage, "日本語")
    }

    func testSummaryAndTagRulesPreserveLimitsAndLocalSwitches() {
        var draft = MobileAIDraft(role: .summary, settings: aiDefaults)
        draft.localEnabled = true
        draft.dailyLimitEnabled = false
        let latest = draft.merged(into: aiDefaults)
        var rules = MobileTranslationRules(settings: aiDefaults, role: .summary)
        rules.rules = [
            AutoRuleView(scope: .all, action: .summarize, minChars: 500, onlyForeign: false),
            AutoRuleView(scope: .source(id: "one"), action: .tag, minChars: 0, onlyForeign: false)
        ]
        let merged = rules.merged(into: latest)
        XCTAssertEqual(merged.rules, aiDefaults.rules + rules.rules)
        XCTAssertTrue(merged.localSummaryEnabled)
        XCTAssertTrue(merged.localTranslationEnabled)
        XCTAssertNil(merged.summaryDailyLimit)
        XCTAssertEqual(merged.translationDailyLimit, 75)
        XCTAssertEqual(MobileTranslationRules(settings: merged, role: .summary).rules, rules.rules)
    }

    func testPageMarginsAcrossCompactAndUnfoldedLayouts() {
        XCTAssertEqual(ReaderTypography().margin, .standard)
        let margins = ReaderPageMargin.allCases
        for width: CGFloat in [320, 390, 640, 768] {
            XCTAssertEqual(margins.map { $0.horizontalInset(containerWidth: width, compactLayout: true) }, [12, 20, 32, 44])
        }
        XCTAssertEqual(margins.map { $0.horizontalInset(containerWidth: 640, compactLayout: false) }, [20, 28, 40, 56])
        XCTAssertEqual(margins.map { $0.horizontalInset(containerWidth: 768, compactLayout: false) }, [20, 28, 54, 104])
        XCTAssertEqual(margins.map { $0.readableWidth(containerWidth: 1000, compactLayout: false) }, [900, 760, 660, 560])
    }
}
