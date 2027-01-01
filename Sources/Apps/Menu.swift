import SceneKit
import UIKit

struct Site {
    let name: String
    let symbol: String
    let color: UIColor
    let url: String?   // nil = المعرض
    var icon = ""      // اسم أيقونة مخصصة اختيارية: icon-<الاسم>.png في مجلد Environments
    var desktop = false // يفتح كمتصفح كمبيوتر (واتساب ويب وتيليجرام وغيرها)
    var live = false    // يلتقط الصفحة مع الفيديو (للمواقع التي تمنع نقل صورة الفيديو)
    var tiktokMonitor = false // يفتح لوحة مراقبة TikTok LIVE المستضافة خارجياً
    var phone = false   // يفتح نافذة الآيفون الافتراضي

    var image: UIImage? { UIImage(named: "icon-\(icon.isEmpty ? "gallery" : icon).png") }
}

private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> UIColor {
    UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1)
}

let sites: [Site] = [
    Site(name: "الآيفون", symbol: "iphone", color: .darkGray, url: nil, icon: "phone", phone: true),
    Site(name: "يوتيوب", symbol: "play.rectangle.fill", color: .systemRed, url: "https://m.youtube.com", icon: "youtube"),
    Site(name: "إنستغرام", symbol: "camera.fill", color: rgb(214, 41, 118), url: "https://www.instagram.com", icon: "instagram", live: true),
    Site(name: "تيك توك", symbol: "music.note", color: .black, url: "https://www.tiktok.com", icon: "tiktok", desktop: true, live: true),
    Site(name: "لايف eyesiq", symbol: "dot.radiowaves.left.and.right", color: .systemPink, url: "https://www.tiktok.com/@eyesiq/live", icon: "tiktok", desktop: true, live: true),
    Site(name: "مراقب TikTok LIVE", symbol: "dot.radiowaves.left.and.right", color: .systemPurple, url: nil, icon: "tiktok", tiktokMonitor: true),
    Site(name: "حساب eyesiq", symbol: "person.crop.circle", color: .darkGray, url: "https://www.tiktok.com/@eyesiq", icon: "tiktok", desktop: true, live: true),
    Site(name: "واتساب", symbol: "phone.fill", color: rgb(37, 180, 90), url: "https://web.whatsapp.com", icon: "whatsapp", desktop: true),
    Site(name: "تيليجرام", symbol: "paperplane.fill", color: rgb(36, 150, 215), url: "https://web.telegram.org/k/", icon: "telegram", desktop: true),
    Site(name: "سناب شات", symbol: "face.smiling.fill", color: rgb(250, 200, 0), url: "https://web.snapchat.com", icon: "snapchat", desktop: true),
    Site(name: "فيسبوك", symbol: "person.2.fill", color: rgb(24, 119, 242), url: "https://m.facebook.com", icon: "facebook", live: true),
    Site(name: "ماسنجر", symbol: "message.fill", color: rgb(0, 132, 255), url: "https://www.messenger.com", icon: "messenger", desktop: true),
    Site(name: "X", symbol: "quote.bubble.fill", color: rgb(20, 20, 20), url: "https://x.com", icon: "x", live: true),
    Site(name: "بينترست", symbol: "pin.fill", color: rgb(230, 0, 35), url: "https://www.pinterest.com", icon: "pinterest"),
    Site(name: "سبوتيفاي", symbol: "headphones", color: rgb(30, 185, 84), url: "https://open.spotify.com", icon: "spotify", desktop: true),
    Site(name: "GitHub", symbol: "chevron.left.forwardslash.chevron.right", color: rgb(40, 44, 52), url: "https://github.com", icon: "github"),
    Site(name: "ريديت", symbol: "bubble.left.and.bubble.right.fill", color: rgb(255, 87, 0), url: "https://www.reddit.com", icon: "reddit"),
    Site(name: "ثريدز", symbol: "at", color: rgb(30, 30, 30), url: "https://www.threads.net", icon: "threads"),
    Site(name: "ديسكورد", symbol: "gamecontroller.fill", color: rgb(88, 101, 242), url: "https://discord.com/app", icon: "discord", desktop: true),
    Site(name: "تويتش", symbol: "tv.fill", color: rgb(145, 70, 255), url: "https://m.twitch.tv", icon: "twitch", live: true),
    Site(name: "لينكدإن", symbol: "briefcase.fill", color: rgb(10, 102, 194), url: "https://www.linkedin.com", icon: "linkedin"),
    Site(name: "جيميل", symbol: "envelope.fill", color: rgb(217, 48, 37), url: "https://mail.google.com", icon: "gmail"),
    Site(name: "الخرائط", symbol: "map.fill", color: rgb(52, 168, 83), url: "https://www.google.com/maps", icon: "maps"),
    Site(name: "درايف", symbol: "icloud.fill", color: rgb(251, 188, 4), url: "https://drive.google.com", icon: "drive"),
    Site(name: "الترجمة", symbol: "character.book.closed.fill", color: rgb(66, 133, 244), url: "https://translate.google.com", icon: "translate"),
    Site(name: "ساوند كلاود", symbol: "music.note.list", color: rgb(255, 85, 0), url: "https://m.soundcloud.com", icon: "soundcloud"),
    Site(name: "يوتيوب ميوزك", symbol: "play.circle.fill", color: rgb(255, 0, 51), url: "https://music.youtube.com", icon: "ytmusic"),
    Site(name: "أمازون", symbol: "cart.fill", color: rgb(255, 153, 0), url: "https://www.amazon.com", icon: "amazon"),
    Site(name: "ويكيبيديا", symbol: "book.fill", color: rgb(90, 90, 90), url: "https://ar.m.wikipedia.org", icon: "wikipedia"),
    Site(name: "الجزيرة", symbol: "newspaper.fill", color: rgb(190, 130, 20), url: "https://www.aljazeera.net", icon: "aljazeera"),
    Site(name: "ChatGPT", symbol: "bubble.left.fill", color: .darkGray, url: "https://chatgpt.com", icon: "chatgpt"),
    Site(name: "Gemini", symbol: "sparkles", color: .systemBlue, url: "https://gemini.google.com", icon: "gemini"),
    Site(name: "Claude", symbol: "asterisk", color: .systemOrange, url: "https://claude.ai", icon: "claude"),
    Site(name: "المتصفح", symbol: "safari", color: .darkGray, url: "https://www.google.com", icon: "google"),
    Site(name: "المعرض", symbol: "photo", color: .darkGray, url: nil)
]

/// القائمة الرئيسية: المواقع / البيئات / الإعدادات
final class MainMenu: Panel {
    enum Tab { case apps, environments, settings }
    private var tab = Tab.apps
    private var appPage = 0
    private var envPage = 0
    private let perPage = 10
    private weak var controller: MainViewController?
    /// شريط تحريك القائمة
    private let mover = Panel(meters: CGSize(width: 0.3, height: 0.06), canvas: CGSize(width: 300, height: 60))
    private var dragDistance: Float = 1.2
    /// بعد تحريك القائمة تبقى مكانها حتى تضغط "رتّب قدامي"
    var userMoved = false

    init(controller: MainViewController) {
        self.controller = controller
        super.init(meters: CGSize(width: 0.9, height: 0.675), canvas: CGSize(width: 800, height: 600))
        addChildNode(mover)
        mover.simdPosition = simd_float3(0, -0.38, 0.01)
        mover.draw { _, s in UIKitDraw.rounded(CGRect(x: 25, y: 24, width: s.width - 50, height: 12), 6, .white) }
        mover.onDragBegan = { [weak self] ray in
            guard let self else { return }
            self.dragDistance = simd_distance(ray.origin, self.mover.simdWorldPosition)
        }
        mover.onDrag = { [weak self] ray in
            guard let self, let c = self.controller else { return }
            self.userMoved = true
            self.simdWorldPosition = ray.origin + ray.dir * self.dragDistance + simd_float3(0, 0.38, 0)
            c.face(self)
        }
        reload()
        // تحديث الساعة والبطارية
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.reload() }
    }
    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        guard let c = controller else { return }
        var spots: [Hotspot] = []

        draw { _, _ in
            // شريط الحالة
            UIDevice.current.isBatteryMonitoringEnabled = true
            let clock = DateFormatter()
            clock.dateFormat = "h:mm"
            let level = UIDevice.current.batteryLevel
            UIKitDraw.glass(CGRect(x: 270, y: 2, width: 260, height: 50), 25)
            UIKitDraw.text(clock.string(from: Date()), in: CGRect(x: 290, y: 2, width: 90, height: 50), size: 22, bold: true)
            UIKitDraw.symbol("battery.100", center: CGPoint(x: 420, y: 27), size: 20)
            UIKitDraw.text(level < 0 ? "--" : "\(Int(level * 100))%", in: CGRect(x: 445, y: 2, width: 70, height: 50), size: 20)
            // اللوحة الرئيسية
            UIKitDraw.glass(CGRect(x: 20, y: 62, width: 760, height: 432), 48)

            func circle(_ i: Int, of total: Int, _ name: String, _ symbol: String, _ color: UIColor,
                        selected: Bool, image: UIImage? = nil, action: @escaping () -> Void) {
                let row = i / 5, col = i % 5
                let count = max(1, min(5, total - row * 5))
                let x = 400 + (CGFloat(col) - CGFloat(count - 1) / 2) * 140
                let y = 175 + CGFloat(row) * 160
                let r = CGRect(x: x - 52, y: y - 52, width: 104, height: 104)
                if let ctx = UIGraphicsGetCurrentContext() {
                    var h: CGFloat = 0, sat: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
                    color.getHue(&h, saturation: &sat, brightness: &v, alpha: &a)
                    ctx.saveGState()
                    ctx.setShadow(offset: CGSize(width: 0, height: 8), blur: 16,
                                  color: UIColor(white: 0, alpha: 0.45).cgColor)
                    color.setFill()
                    ctx.fillEllipse(in: r)
                    ctx.restoreGState()
                    ctx.saveGState()
                    ctx.addEllipse(in: r)
                    ctx.clip()
                    UIKitDraw.gradient(r, UIColor(hue: h, saturation: sat * 0.6, brightness: min(1, v + 0.3), alpha: 1),
                                       UIColor(hue: h, saturation: sat, brightness: v * 0.8, alpha: 1))
                    UIColor(white: 1, alpha: 0.16).setFill()
                    ctx.fillEllipse(in: CGRect(x: r.minX + 10, y: r.minY - 30, width: r.width - 20, height: 70))
                    ctx.restoreGState()
                    UIColor(white: 1, alpha: 0.4).setStroke()
                    let rim = UIBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
                    rim.lineWidth = 2
                    rim.stroke()
                }
                if selected {
                    UIColor.white.setStroke()
                    let ring = UIBezierPath(ovalIn: r.insetBy(dx: 3, dy: 3))
                    ring.lineWidth = 6
                    ring.stroke()
                }
                if let image, let ctx = UIGraphicsGetCurrentContext() {
                    ctx.saveGState()
                    ctx.addEllipse(in: r)
                    ctx.clip()
                    image.draw(in: r)
                    ctx.restoreGState()
                } else {
                    UIKitDraw.symbol(symbol, center: CGPoint(x: x, y: y), size: 44)
                }
                                UIKitDraw.text(name, in: CGRect(x: x - 65, y: y + 58, width: 130, height: 32), size: 20)
                spots.append(Hotspot(rect: r, action: action))
            }

            // الشريط السفلي
            UIKitDraw.glass(CGRect(x: 140, y: 506, width: 520, height: 90), 45)
            let dock: [(Tab?, String, () -> Void)] = [
                (.apps, "square.grid.2x2.fill", {}),
                (.environments, "mountain.2.fill", {}),
                (.settings, "slider.horizontal.3", {}),
                (nil, "scope", { [weak self, weak c] in self?.userMoved = false; c?.recenter() }),
                (nil, "xmark", { [weak c] in c?.closeAll() })
            ]
            for (i, d) in dock.enumerated() {
                let r = CGRect(x: 150 + CGFloat(i) * 100, y: 514, width: 100, height: 74)
                UIKitDraw.orb(CGRect(x: r.midX - 33, y: r.midY - 33, width: 66, height: 66), active: d.0 == tab)
                UIKitDraw.symbol(d.1, center: CGPoint(x: r.midX, y: r.midY), size: 28)
                spots.append(Hotspot(rect: r) { [weak self] in
                    if let t = d.0 { self?.tab = t; self?.reload() } else { d.2() }
                })
            }

            switch tab {
            case .apps:
                let pages = max(1, (sites.count + perPage - 1) / perPage)
                if appPage >= pages { appPage = 0 }
                let start = appPage * perPage
                let slice = Array(sites[start..<min(start + perPage, sites.count)])
                for (i, s) in slice.enumerated() {
                    circle(i, of: slice.count, s.name, s.symbol, s.color, selected: false, image: s.image) { [weak c] in c?.open(s) }
                }
                if pages > 1 {
                    // أزرار التنقل بين صفحات التطبيقات
                    let prev = CGRect(x: 250, y: 432, width: 110, height: 52)
                    let next = CGRect(x: 440, y: 432, width: 110, height: 52)
                    UIKitDraw.glass(prev, 28)
                    UIKitDraw.symbol("chevron.right", center: CGPoint(x: prev.midX, y: prev.midY), size: 26)
                    UIKitDraw.glass(next, 28)
                    UIKitDraw.symbol("chevron.left", center: CGPoint(x: next.midX, y: next.midY), size: 26)
                    UIKitDraw.text("\(appPage + 1) / \(pages)", in: CGRect(x: 360, y: 432, width: 80, height: 52), size: 24)
                    spots.append(Hotspot(rect: prev) { [weak self] in
                        guard let self else { return }
                        self.appPage = (self.appPage + pages - 1) % pages
                        self.reload()
                    })
                    spots.append(Hotspot(rect: next) { [weak self] in
                        guard let self else { return }
                        self.appPage = (self.appPage + 1) % pages
                        self.reload()
                    })
                }
            case .environments:
                // بطاقات البيئات
                let every = VREnvironment.allCases.filter { $0.isAvailable }
                let envPages = (every.count + 8) / 9
                let all = Array(every.dropFirst((envPage % envPages) * 9).prefix(9))
                let next = CGRect(x: 280, y: 484, width: 240, height: 48)
                UIKitDraw.rounded(next, 24, UIColor(white: 1, alpha: 0.2))
                UIKitDraw.text("التالي \(envPage % envPages + 1) / \(envPages)", in: next.insetBy(dx: 0, dy: 8), size: 24)
                spots.append(Hotspot(rect: next) { [weak self] in
                    self?.envPage += 1
                    self?.reload()
                })
                let rows = max(1, (all.count + 2) / 3)
                let h = min(180, (400 - CGFloat(rows - 1) * 14) / CGFloat(rows))
                for (i, e) in all.enumerated() {
                    let r = CGRect(x: 48 + CGFloat(i % 3) * 238, y: 78 + CGFloat(i / 3) * (h + 14), width: 228, height: h)
                    if let ctx = UIGraphicsGetCurrentContext() {
                        ctx.saveGState()
                        UIBezierPath(roundedRect: r, cornerRadius: 24).addClip()
                        UIKitDraw.gradient(r, e.color.withAlphaComponent(0.7), e.color)
                        ctx.restoreGState()
                    }
                    if c.environment == e {
                        UIColor.white.setStroke()
                        let ring = UIBezierPath(roundedRect: r.insetBy(dx: 3, dy: 3), cornerRadius: 21)
                        ring.lineWidth = 6
                        ring.stroke()
                    }
                    UIKitDraw.symbol(e.symbol, center: CGPoint(x: r.midX, y: r.midY - 14), size: min(40, h * 0.3))
                    UIKitDraw.text(e.title, in: CGRect(x: r.minX, y: r.maxY - 40, width: r.width, height: 32), size: 20, bold: true)
                    spots.append(Hotspot(rect: r) { [weak self, weak c] in
                        c?.environment = e
                        self?.reload()
                    })
                }
            case .settings:
                // مركز التحكم
                var items: [(String, String, Bool, () -> Void)] = [
                    ("وضع النظارة", "eyeglasses", c.stereo, { [weak c] in c?.stereo.toggle() }),
                    ("التحديد بالنظر", "eye.fill", c.gazeEnabled, { [weak c] in c?.gazeEnabled.toggle() }),
                    ("تتبع اليد", "hand.raised.fill", c.handEnabled, { [weak c] in c?.handEnabled.toggle() }),
                    ("النقر بالإصبع", "hand.point.up.left.fill", c.fingerTapEnabled, { [weak c] in c?.fingerTapEnabled.toggle() }),
                    ("الزاوية العريضة 0.5×", "camera.metering.matrix", c.ultraWideEnabled, { [weak c] in c?.ultraWideEnabled.toggle() }),
                    ("الشخص أمام النوافذ", "person.fill", c.foregroundOcclusionEnabled, { [weak c] in c?.foregroundOcclusionEnabled.toggle() }),
                    ("انحناء الشاشات", "tv.fill", c.curvedScreens, { [weak c] in c?.curvedScreens.toggle() }),
                    ("الكاميرا", "camera.fill", !c.cameraDisabled, { [weak c] in c?.cameraDisabled.toggle() }),
                    ("بروكسي / VPN", "network", c.proxyEnabled, { [weak c] in c?.configureProxy() })
                ]
                if !c.ultraWideSupported {
                    items.removeAll { $0.0 == "الزاوية العريضة 0.5×" }
                }
                let rows = (items.count + 1) / 2
                let compact = rows >= 5
                let rowStep: CGFloat = compact ? 82 : 102
                let rowH: CGFloat = compact ? 74 : 92
                let dotSize: CGFloat = compact ? 52 : 60
                for (i, item) in items.enumerated() {
                    let r = CGRect(x: 48 + CGFloat(i % 2) * 360, y: (compact ? 74 : 76) + CGFloat(i / 2) * rowStep, width: 344, height: rowH)
                    UIKitDraw.glass(r, compact ? 26 : 30)
                    let dot = CGRect(x: r.maxX - dotSize - 18, y: r.midY - dotSize / 2, width: dotSize, height: dotSize)
                    UIKitDraw.orb(dot, active: item.2)
                    UIKitDraw.symbol(item.1, center: CGPoint(x: dot.midX, y: dot.midY), size: compact ? 22 : 25, color: item.2 ? .white : UIColor(white: 0.75, alpha: 1))
                    UIKitDraw.text(item.0, in: CGRect(x: r.minX + 10, y: r.minY + (compact ? 9 : 12), width: 242, height: compact ? 30 : 34), size: compact ? 20 : 23, bold: true)
                    UIKitDraw.text(item.2 ? "مفعّل" : "متوقف", in: CGRect(x: r.minX + 10, y: r.minY + (compact ? 40 : 48), width: 242, height: compact ? 26 : 30), size: compact ? 16 : 18)
                    spots.append(Hotspot(rect: r) { [weak self] in item.3(); self?.reload() })
                }
            }
        }
        hotspots = spots
    }
}

/// لوحة مفاتيح عربية / إنجليزية (كبير وصغير) مع الرموز
final class Keyboard: Panel {
    weak var target: BrowserWindow?
    private var arabic = true
    private var symbols = false
    private var shift = 0 // 0 صغير، 1 حرف واحد كبير، 2 كابتل ثابت

    init() {
        super.init(meters: CGSize(width: 0.8, height: 0.35), canvas: CGSize(width: 960, height: 420))
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func press(_ k: String) {
        target?.type(k)
        if shift == 1 {
            shift = 0
            reload()
        }
    }

    private func reload() {
        let digits = "1234567890".map(String.init)
        let rows: [String]
        if symbols {
            rows = ["@#$&%*-+()", "!\"':;/?_=~", ".,<>[]{}\\|^€"]
        } else if arabic {
            rows = ["ضصثقفغعهخحج", "شسيبلاتنمكط", "ئءؤرىةوزظذد"]
        } else {
            let english = ["qwertyuiop", "asdfghjkl", "zxcvbnm.@"]
            rows = shift > 0 ? english.map { $0.uppercased() } : english
        }
        let letters = rows.map { $0.map(String.init) }
        let rtl = arabic && !symbols
        var spots: [Hotspot] = []
        draw { _, size in
            UIKitDraw.glass(CGRect(origin: .zero, size: size), 40)
            func key(_ label: String, _ r: CGRect, active: Bool = false, _ action: @escaping () -> Void) {
                UIKitDraw.rounded(r.insetBy(dx: 5, dy: 5), 24, UIColor(white: 1, alpha: active ? 0.42 : 0.11))
                UIKitDraw.text(label, in: r, size: 32)
                spots.append(Hotspot(rect: r, action: action))
            }
            for (row, keys) in ([digits] + letters).enumerated() {
                let w = 940 / CGFloat(keys.count)
                for (i, k) in keys.enumerated() {
                    // العربية تبدأ من اليمين
                    let col = (rtl && row > 0) ? keys.count - 1 - i : i
                    key(k, CGRect(x: 10 + CGFloat(col) * w, y: 10 + CGFloat(row) * 80, width: w, height: 80)) {
                        [weak self] in self?.press(k) }
                }
            }
            key(arabic ? "EN" : "ع", CGRect(x: 10, y: 330, width: 100, height: 80)) { [weak self] in
                self?.arabic.toggle(); self?.symbols = false; self?.reload() }
            key(symbols ? "ABC" : "@#$", CGRect(x: 110, y: 330, width: 120, height: 80), active: symbols) {
                [weak self] in self?.symbols.toggle(); self?.reload() }
            key(shift == 2 ? "⇪" : "⇧", CGRect(x: 230, y: 330, width: 100, height: 80), active: shift > 0) {
                [weak self] in
                guard let self else { return }
                if self.arabic { self.arabic = false }
                self.symbols = false
                self.shift = (self.shift + 1) % 3
                self.reload() }
            key("مسافة", CGRect(x: 330, y: 330, width: 320, height: 80)) { [weak self] in self?.target?.type(" ") }
            key("⌫", CGRect(x: 650, y: 330, width: 100, height: 80)) { [weak self] in self?.target?.backspace() }
            key("⏎", CGRect(x: 750, y: 330, width: 100, height: 80)) { [weak self] in self?.target?.enter() }
            key("✕", CGRect(x: 850, y: 330, width: 100, height: 80)) { [weak self] in self?.removeFromParentNode() }
        }
        hotspots = spots
    }
}
