import SceneKit
import UIKit
import Photos
import AVFoundation

/// المعرض: يجلب كل الصور والفيديوهات دفعة واحدة، ويُرسم الظاهر منها فقط،
/// ويُمرَّر بالسحب (أو عجلة الماوس) بدل أزرار الصفحات.
final class GalleryWindow: FloatingWindow {
    private var fetch: PHFetchResult<PHAsset>?
    private let thumbs = NSCache<NSString, UIImage>()
    private var requested = Set<String>()
    private var filter: PHAssetMediaType?
    private var scrollY: CGFloat = 0
    private var velocity: CGFloat = 0
    private var lastScrollTime = Date.distantPast
    private var dirty = true
    private var link: CADisplayLink?

    private let columns = 5
    private let pitchX: CGFloat = 192
    private let pitchY: CGFloat = 180
    private let gridTop: CGFloat = 95
    private let canvasSize = CGSize(width: 1000, height: 650)

    init(controller: MainViewController) {
        super.init(meters: CGSize(width: 1.1, height: 0.715), canvas: CGSize(width: 1000, height: 650),
                   controller: controller)
        thumbs.countLimit = 400
        toolbar.removeFromParentNode()
        let bar = Toolbar(items: [("xmark", { [weak self] in self?.close() })])
        bar.simdPosition = toolbar.simdPosition
        addChildNode(bar)

        screen.onScroll = { [weak self] _, dy, _ in self?.scrollBy(dy) }

        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.preferredFramesPerSecond = 45
        l.add(to: .main, forMode: .common)
        link = l

        redraw()
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] _ in
            DispatchQueue.main.async { self?.load() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func close() {
        link?.invalidate()
        link = nil
        super.close()
    }

    // MARK: التحميل (كل العناصر دفعة واحدة، بدون حد ولا صفحات)

    private func load() {
        let o = PHFetchOptions()
        o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if let filter {
            fetch = PHAsset.fetchAssets(with: filter, options: o)
        } else {
            fetch = PHAsset.fetchAssets(with: o)
        }

        scrollY = 0
        velocity = 0
        requested.removeAll()
        preload()
        dirty = true
    }

    // MARK: التمرير

    private var maxScroll: CGFloat {
        let rows = ((fetch?.count ?? 0) + columns - 1) / columns
        let content = CGFloat(rows) * pitchY + 20
        return max(0, content - (canvasSize.height - gridTop))
    }

    private func setScroll(_ y: CGFloat) {
        let clamped = min(maxScroll, max(0, y))
        if clamped != scrollY {
            scrollY = clamped
            dirty = true
        } else {
            velocity = 0
        }
    }

    private func scrollBy(_ dy: CGFloat) {
        velocity = velocity * 0.5 + dy * 0.5
        lastScrollTime = Date()
        setScroll(scrollY + dy)
    }

    @objc private func tick() {
        // بعد رفع الإصبع يكمل التمرير بزخم يتباطأ تدريجياً
        if Date().timeIntervalSince(lastScrollTime) > 0.08 {
            if abs(velocity) > 0.8 {
                setScroll(scrollY + velocity)
                velocity *= 0.93
            } else {
                velocity = 0
            }
        }
        if dirty {
            dirty = false
            redraw()
        }
    }

    // MARK: المصغّرات

    private let cache = PHCachingImageManager()
    private static let thumbSize = CGSize(width: 240, height: 224)

    /// يجهّز المصغّرات مقدماً ويطلب أول دفعة كبيرة مرة واحدة
    private func preload() {
        guard let fetch, fetch.count > 0 else { return }
        let first = (0..<min(fetch.count, 200)).map { fetch.object(at: $0) }
        let o = PHImageRequestOptions()
        o.isNetworkAccessAllowed = true
        o.resizeMode = .fast
        cache.startCachingImages(for: first, targetSize: Self.thumbSize, contentMode: .aspectFill, options: o)
        first.forEach { requestThumb($0) }
    }

    private func requestThumb(_ a: PHAsset) {
        let key = a.localIdentifier
        guard !requested.contains(key) else { return }
        requested.insert(key)
        let o = PHImageRequestOptions()
        o.isNetworkAccessAllowed = true
        o.deliveryMode = .opportunistic
        o.resizeMode = .fast
        cache.requestImage(for: a, targetSize: Self.thumbSize,
                                              contentMode: .aspectFill, options: o) { [weak self] img, info in
            let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
            DispatchQueue.main.async {
                guard let self else { return }
                if let img {
                    self.thumbs.setObject(img, forKey: key as NSString)
                    self.dirty = true
                }
                if !degraded { self.requested.remove(key) }
            }
        }
    }

    // MARK: الرسم (الظاهر فقط)

    private func redraw() {
        var spots: [Hotspot] = []
        let size = canvasSize
        let grid = CGRect(x: 0, y: gridTop, width: size.width, height: size.height - gridTop)
        let count = fetch?.count ?? 0
        let rows = (count + columns - 1) / columns
        let firstRow = max(0, Int(floor((scrollY - 10) / pitchY)))
        let lastRow = rows == 0 ? -1 : min(rows - 1, Int(ceil((scrollY + grid.height) / pitchY)))
        let maxY = maxScroll

        screen.draw { ctx, _ in
            UIKitDraw.glass(CGRect(origin: .zero, size: size), 44)

            ctx.saveGState()
            ctx.clip(to: grid)
            if lastRow >= firstRow {
                for row in firstRow...lastRow {
                    for col in 0..<columns {
                        let i = row * columns + col
                        if i >= count { break }
                        let r = CGRect(x: 25 + CGFloat(col) * pitchX,
                                       y: gridTop + 10 + CGFloat(row) * pitchY - scrollY,
                                       width: 182, height: 170)
                        guard r.maxY > grid.minY, r.minY < grid.maxY,
                              let a = fetch?.object(at: i) else { continue }
                        UIKitDraw.rounded(r, 14, UIColor(white: 0.18, alpha: 1))
                        if let t = thumbs.object(forKey: a.localIdentifier as NSString) {
                            ctx.saveGState()
                            UIBezierPath(roundedRect: r, cornerRadius: 14).addClip()
                            let s = max(r.width / t.size.width, r.height / t.size.height)
                            let w = t.size.width * s, h = t.size.height * s
                            t.draw(in: CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h))
                            ctx.restoreGState()
                        } else {
                            requestThumb(a)
                        }
                        if a.mediaType == .video {
                            UIKitDraw.symbol("play.circle.fill", center: CGPoint(x: r.midX, y: r.midY), size: 40)
                            let secs = Int(a.duration.rounded())
                            let label = String(format: "%d:%02d", secs / 60, secs % 60)
                            UIKitDraw.text(label, in: CGRect(x: r.maxX - 70, y: r.maxY - 30, width: 62, height: 24), size: 17, bold: true)
                        }
                        let tappable = r.intersection(grid)
                        if !tappable.isNull, tappable.height > 20 {
                            spots.append(Hotspot(rect: tappable) { [weak self] in self?.open(a) })
                        }
                    }
                }
            }
            ctx.restoreGState()

            // شريط التمرير
            if maxY > 0 {
                let track = CGRect(x: size.width - 14, y: gridTop + 8, width: 6, height: grid.height - 16)
                let thumbH = max(40, track.height * grid.height / (grid.height + maxY))
                let thumbY = track.minY + (scrollY / maxY) * (track.height - thumbH)
                UIKitDraw.rounded(CGRect(x: track.minX, y: thumbY, width: track.width, height: thumbH), 3,
                                  UIColor(white: 1, alpha: 0.5))
            }

            UIKitDraw.text("المعرض", in: CGRect(x: 820, y: 20, width: 160, height: 50), size: 34, bold: true)
            let filters: [(String, PHAssetMediaType?)] = [("الكل", nil), ("فيديوهات", .video), ("صور", .image)]
            for (i, f) in filters.enumerated() {
                let r = CGRect(x: 30 + CGFloat(i) * 170, y: 20, width: 160, height: 55)
                UIKitDraw.rounded(r, 27, UIColor(white: 1, alpha: filter == f.1 ? 0.35 : 0.12))
                UIKitDraw.text(f.0, in: r, size: 24)
                spots.insert(Hotspot(rect: r) { [weak self] in self?.filter = f.1; self?.load() }, at: 0)
            }
            if count > 0 {
                UIKitDraw.text("\(count)", in: CGRect(x: 540, y: 20, width: 120, height: 55), size: 22,
                               color: UIColor(white: 1, alpha: 0.6))
            }
        }
        screen.hotspots = spots
    }

    // MARK: الفتح

    private func open(_ a: PHAsset) {
        if a.mediaType == .video {
            let o = PHVideoRequestOptions()
            o.isNetworkAccessAllowed = true
            PHImageManager.default().requestPlayerItem(forVideo: a, options: o) { [weak self] item, _ in
                guard let item else { return }
                DispatchQueue.main.async {
                    guard let c = self?.controller else { return }
                    c.add(MediaWindow(item: item,
                                      aspect: CGSize(width: a.pixelWidth, height: a.pixelHeight),
                                      controller: c))
                }
            }
        } else {
            let o = PHImageRequestOptions()
            o.isNetworkAccessAllowed = true
            o.deliveryMode = .highQualityFormat
            PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: 2048, height: 2048),
                                                  contentMode: .aspectFit, options: o) { [weak self] img, _ in
                guard let img else { return }
                DispatchQueue.main.async {
                    guard let c = self?.controller else { return }
                    c.add(MediaWindow(image: img, controller: c, spatial: true))
                }
            }
        }
    }
}
