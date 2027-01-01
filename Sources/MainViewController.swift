import UIKit
import SceneKit
import AVFoundation
import WebKit
import Network

/// المنسق الرئيسي: يربط حلقة التطبيق الواحدة
/// (الحساسات ← الإدراك ← الإدخال الموحّد ← الحالة ← العرض)
final class MainViewController: UIViewController {
    // الطبقات المعمارية
    private let sensors = SensorManager()
    private let hand = HandTracker()
    private let voice = VoiceInput()
    private let windowManager = WindowManager()
    private let renderer = SpatialRenderer()
    private var input: InputController!

    // الواجهة الأساسية
    private let keyboard = Keyboard()
    private var menu: MainMenu!
    private var refreshTimer: Timer?

    // MARK: خصائص الإعدادات المترابطة مع القائمة

    var gazeEnabled: Bool {
        get { input?.gazeEnabled ?? false }
        set { input?.gazeEnabled = newValue }
    }
    var handEnabled: Bool {
        get { input?.handEnabled ?? true }
        set { input?.handEnabled = newValue }
    }
    /// النقر المباشر بالإصبع على الصفحات والتطبيقات (محفوظ في الإعدادات)
    var fingerTapEnabled: Bool = (UserDefaults.standard.object(forKey: "azawyFingerTapEnabled") as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(fingerTapEnabled, forKey: "azawyFingerTapEnabled")
            input?.fingerTapEnabled = fingerTapEnabled
        }
    }
    /// استخدام كاميرا الزاوية العريضة 0.5× لمجال رؤية أكبر (مع رجوع تلقائي لـ ARKit إذا لم تتوفر)
    var ultraWideEnabled: Bool = {
        if let saved = UserDefaults.standard.object(forKey: "azawyUltraWideEnabled") as? Bool {
            return saved && SensorManager.isUltraWideSupported
        }
        return SensorManager.isUltraWideSupported
    }() {
        didSet {
            UserDefaults.standard.set(ultraWideEnabled, forKey: "azawyUltraWideEnabled")
            applyCameraMode()
        }
    }
    var ultraWideSupported: Bool { SensorManager.isUltraWideSupported }
    var stereo: Bool {
        get { renderer.stereo }
        set { renderer.stereo = newValue; view.setNeedsLayout() }
    }
    var foregroundOcclusionEnabled: Bool {
        get { renderer.foregroundOcclusionEnabled }
        set { renderer.foregroundOcclusionEnabled = newValue }
    }
    var curvedScreens: Bool {
        get { windowManager.curvedScreens }
        set { windowManager.curvedScreens = newValue }
    }
    var environment: VREnvironment {
        get { renderer.environment }
        set { renderer.environment = newValue }
    }
    /// تعطيل الكاميرا بالكامل والاعتماد على الجيروسكوب فقط (مفيد في الظلام)
    var cameraDisabled = UserDefaults.standard.bool(forKey: "azawyCameraDisabled") {
        didSet {
            UserDefaults.standard.set(cameraDisabled, forKey: "azawyCameraDisabled")
            applyCameraMode()
        }
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var prefersStatusBarHidden: Bool { true }
    // يخفي مؤشر iOS الخاص بالماوس/التراك باد: بدونها كان النقر يصل مرتين (من iOS ومن مؤشر المشهد)
    override var prefersPointerLocked: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    // يمنع النظام من تأخير اللمس عند حواف الشاشة (كان يجعل أزرار الحواف تحتاج أكثر من محاولة)
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }

    override func viewDidLoad() {
        super.viewDidLoad()

        // 1. طبقة العرض
        renderer.attach(to: view)

        // 2. طبقة الحالة
        windowManager.renderer = renderer
        windowManager.keyboard = keyboard
        windowManager.getEnvironment = { [weak self] in self?.renderer.environment ?? .room }
        windowManager.setEnvironment = { [weak self] env in self?.renderer.environment = env }

        menu = MainMenu(controller: self)
        windowManager.menu = menu
        renderer.addNode(menu)

        // 3. طبقة الإدخال الموحّدة (اللمس + الماوس + اليد + النقر بالإصبع + النظر)
        input = InputController(renderer: renderer, hostView: view)
        input.fingerTapEnabled = fingerTapEnabled
        input.onOpenMenu = { [weak self] ray in self?.windowManager.openMenuOnHand(ray: ray) }
        input.onMoveMenu = { [weak self] ray in self?.windowManager.updateMenuOnHand(ray: ray) }
        input.onCloseMenu = { [weak self] in self?.windowManager.closeMenu() }
        input.install()

        // 4. طبقة الإدراك (يدان: إحداهما للقائمة والأخرى للتأشير والنقر والقرص)
        hand.onUpdate = { [weak self] hands in
            self?.input.handleHandUpdate(hands: hands)
        }

        // 5. طبقة الحساسات ← تحديث العرض والإدراك والإدخال في حلقة واحدة
        sensors.isRoomVisible = { [weak self] in self?.renderer.environment == .room }
        sensors.isForegroundOcclusionEnabled = { [weak self] in self?.renderer.foregroundOcclusionEnabled ?? false }
        sensors.interfaceOrientation = { [weak self] in self?.view.window?.windowScene?.interfaceOrientation }
        sensors.onForegroundImage = { [weak self] image in
            self?.renderer.updateForegroundImage(image)
        }
        sensors.onGyroTick = { [weak self] transform, frameCount in
            guard let self else { return }
            self.renderer.updateHead(transform: transform)
            if self.windowManager.needsRecenter, frameCount > 15 {
                self.windowManager.recenter()
            }
            self.input.updatePointer()
        }
        sensors.onFrame = { [weak self] frame in
            guard let self else { return }
            self.renderer.updateHead(transform: frame.headTransform)
            self.renderer.updateIntrinsics(frame.intrinsics, imageSize: frame.imageSize)
            if frame.frameCount % 60 == 1 { self.renderer.updateProjection() }
            if self.windowManager.needsRecenter, frame.frameCount > 15 { self.windowManager.recenter() }
            if let cg = frame.cameraImage { self.renderer.updateCameraImage(cg) }
            if self.handEnabled, let buffer = frame.pixelBuffer {
                self.hand.process(buffer, orientation: frame.orientation)
            }
            self.input.updatePointer()
        }

        applyProxy()
        sensors.startMotionFallback()
        try? AVAudioSession.sharedInstance().setCategory(.playback)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        applyCameraMode()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 45, repeats: true) { [weak self] _ in
            self?.windowManager.refreshBrowsers()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        renderer.layout(in: view.bounds)
    }

    deinit {
        refreshTimer?.invalidate()
        sensors.stop()
        input?.cleanup()
    }

    private func applyCameraMode() {
        renderer.cameraDisabled = cameraDisabled
        windowManager.needsRecenter = true
        if cameraDisabled {
            renderer.clearCameraAndForeground()
            // تتبع اليد يحتاج الكاميرا، فنفعّل التحديد بالنظر بدلاً منه
            gazeEnabled = true
        }
        sensors.applyCameraMode(
            disabled: cameraDisabled,
            ultraWide: ultraWideEnabled,
            currentHeadPosition: renderer.head.simdPosition
        )
    }

    // MARK: تمرير عمليات النوافذ إلى مدير الحالة

    func face(_ node: SCNNode) { windowManager.face(node) }
    func recenter() {
        if !menu.userMoved { input?.markMenuDetached() }
        windowManager.recenter()
    }
    func add(_ window: FloatingWindow) { windowManager.add(window) }
    func didClose(_ window: FloatingWindow) { windowManager.didClose(window) }
    func closeAll() { windowManager.closeAll() }
    func toggleKeyboard(for window: BrowserWindow) { windowManager.toggleKeyboard(for: window) }
    func showKeyboard(for window: BrowserWindow) { windowManager.showKeyboard(for: window) }

    /// الحاوية التي توضع فيها صفحات الويب (تستعملها النوافذ المنبثقة أيضاً)
    var browserHost: UIView { view.viewForBrowsers(below: renderer.content) }

    // MARK: فتح التطبيقات

    func open(_ site: Site) {
        if site.phone {
            add(BrowserWindow(url: nil, site: nil, configuration: nil, desktop: false,
                              host: browserHost, controller: self, phone: true))
            return
        }
        if site.tiktokMonitor {
            openTikTokMonitor()
            return
        }
        if let s = site.url, let url = URL(string: s) {
            add(BrowserWindow(url: url, site: site, configuration: nil, desktop: site.desktop,
                              host: browserHost, controller: self))
        } else {
            add(GalleryWindow(controller: self))
        }
    }

    /// يفتح لوحة TikTok LIVE على خادم المستخدم بعد إدخال عنوان HTTPS.
    private func openTikTokMonitor() {
        let alert = UIAlertController(
            title: "مراقب TikTok LIVE",
            message: "أدخل عنوان HTTPS لخادم Node.js الذي نشرته. مثال: https://your-name.duckdns.org",
            preferredStyle: .alert
        )
        alert.addTextField { field in
            field.placeholder = "https://..."
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.text = UserDefaults.standard.string(forKey: "azawyTikTokLiveServerURL")
        }
        alert.addAction(UIAlertAction(title: "إلغاء", style: .cancel))
        alert.addAction(UIAlertAction(title: "فتح اللوحة", style: .default) { [weak self, weak alert] _ in
            guard let self, let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: raw), url.scheme?.lowercased() == "https",
                  url.host != nil else {
                let error = UIAlertController(title: "عنوان غير صالح", message: "استخدم عنوان HTTPS صحيحاً للخادم.", preferredStyle: .alert)
                error.addAction(UIAlertAction(title: "حسناً", style: .default))
                self?.present(error, animated: true)
                return
            }
            UserDefaults.standard.set(url.absoluteString, forKey: "azawyTikTokLiveServerURL")
            let monitor = Site(name: "مراقب TikTok LIVE", symbol: "dot.radiowaves.left.and.right",
                               color: .systemPurple, url: url.absoluteString, icon: "tiktok", live: false)
            self.add(BrowserWindow(url: url, site: monitor, configuration: nil, desktop: false,
                                   host: self.browserHost, controller: self))
        })
        present(alert, animated: true)
    }

    // MARK: بروكسي (يمر عبره كل تصفح النوافذ)

    var proxyEnabled: Bool {
        let d = UserDefaults.standard
        return d.bool(forKey: "azawyProxyOn") && !(d.string(forKey: "azawyProxyHost") ?? "").isEmpty
    }

    /// يطبق البروكسي المحفوظ على مخزن WebKit المشترك (iOS 17 فأحدث)
    func applyProxy() {
        guard #available(iOS 17.0, *) else { return }
        let d = UserDefaults.standard
        let store = WKWebsiteDataStore.default()
        guard proxyEnabled, let host = d.string(forKey: "azawyProxyHost"),
              let port = NWEndpoint.Port(rawValue: UInt16(clamping: d.integer(forKey: "azawyProxyPort"))) else {
            store.proxyConfigurations = []
            return
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        var config = d.string(forKey: "azawyProxyType") == "http"
            ? ProxyConfiguration(httpCONNECTProxy: endpoint)
            : ProxyConfiguration(socksv5Proxy: endpoint)
        if let user = d.string(forKey: "azawyProxyUser"), !user.isEmpty {
            config.applyCredential(username: user, password: Keychain.get("proxyPassword") ?? "")
        }
        store.proxyConfigurations = [config]
    }

    func configureProxy() {
        guard #available(iOS 17.0, *) else {
            let a = UIAlertController(title: "غير مدعوم", message: "البروكسي يحتاج iOS 17 أو أحدث.", preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "حسناً", style: .default))
            present(a, animated: true)
            return
        }
        let d = UserDefaults.standard
        let alert = UIAlertController(
            title: "بروكسي / VPN",
            message: "أدخل خادم SOCKS5 أو HTTP خاصاً بك. كل تصفح النوافذ سيمر عبره. (VPN كامل للنظام غير ممكن داخل تطبيق موقّع بحساب مجاني.)",
            preferredStyle: .alert
        )
        func field(_ placeholder: String, _ text: String?, secure: Bool = false, number: Bool = false) {
            alert.addTextField { f in
                f.placeholder = placeholder
                f.text = text
                f.autocapitalizationType = .none
                f.autocorrectionType = .no
                f.isSecureTextEntry = secure
                if number { f.keyboardType = .numberPad }
            }
        }
        field("العنوان (host)", d.string(forKey: "azawyProxyHost"))
        field("المنفذ (port)", d.integer(forKey: "azawyProxyPort") > 0 ? String(d.integer(forKey: "azawyProxyPort")) : nil, number: true)
        field("اسم المستخدم (اختياري)", d.string(forKey: "azawyProxyUser"))
        field("كلمة المرور (اختياري)", Keychain.get("proxyPassword"), secure: true)
        func save(_ type: String) {
            let t = alert.textFields?.map { $0.text?.trimmingCharacters(in: .whitespaces) ?? "" } ?? []
            guard t.count == 4, !t[0].isEmpty, let port = Int(t[1]), (1...65535).contains(port) else {
                let e = UIAlertController(title: "بيانات غير صالحة", message: "تأكد من العنوان والمنفذ.", preferredStyle: .alert)
                e.addAction(UIAlertAction(title: "حسناً", style: .default))
                present(e, animated: true)
                return
            }
            d.set(t[0], forKey: "azawyProxyHost")
            d.set(port, forKey: "azawyProxyPort")
            d.set(t[2], forKey: "azawyProxyUser")
            Keychain.set(t[3], for: "proxyPassword")
            d.set(type, forKey: "azawyProxyType")
            d.set(true, forKey: "azawyProxyOn")
            applyProxy()
            menu.reload()
            // نافذة تعرض عنوانك الحالي للتأكد أن البروكسي يعمل
            if let url = URL(string: "https://ipinfo.io") {
                add(BrowserWindow(url: url, site: nil, configuration: nil, desktop: false,
                                  host: browserHost, controller: self))
            }
        }
        alert.addAction(UIAlertAction(title: "تفعيل SOCKS5", style: .default) { _ in save("socks5") })
        alert.addAction(UIAlertAction(title: "تفعيل HTTP", style: .default) { _ in save("http") })
        if proxyEnabled {
            alert.addAction(UIAlertAction(title: "إيقاف", style: .destructive) { [weak self] _ in
                d.set(false, forKey: "azawyProxyOn")
                self?.applyProxy()
                self?.menu.reload()
            })
        }
        alert.addAction(UIAlertAction(title: "إلغاء", style: .cancel))
        present(alert, animated: true)
    }

    // MARK: الإدخال الصوتي

    /// يكتب كلامك في الحقل المحدد (اضغط على حقل البحث أولاً)
    func voiceInput(for window: BrowserWindow) {
        input?.voiceActive = true
        renderer.setCursorColor(.systemRed)
        voice.listen { [weak window] text in window?.type(text) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.input?.voiceActive = false
            self?.renderer.setCursorColor(.white)
        }
    }
}

private extension UIView {
    /// حاوية خلف شاشة العرض توضع فيها صفحات الويب
    func viewForBrowsers(below top: UIView) -> UIView {
        if let v = viewWithTag(77) { return v }
        let v = UIView(frame: bounds)
        v.tag = 77
        v.isUserInteractionEnabled = false
        insertSubview(v, belowSubview: top)
        return v
    }
}
