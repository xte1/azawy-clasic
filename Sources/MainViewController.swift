import UIKit
import SceneKit
import ARKit
import AVFoundation
import GameController
import CoreMotion
import WebKit
import Network

private struct Hit {
    let panel: Panel
    let point: CGPoint
    let world: simd_float3
}

final class MainViewController: UIViewController, ARSessionDelegate, UIGestureRecognizerDelegate {
    private let session = ARSession()
    private let scene = SCNScene()
    private let content = UIView()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private var cameraLayers: [CALayer] = []
    private var views: [SCNView] = []
    // طبقة مقدمة شفافة من قناع ARKit؛ تسمح بظهور الشخص أمام النوافذ الافتراضية.
    private var foregroundViews: [UIImageView] = []
    private var lastForegroundFrame = 0
    private let head = SCNNode()
    private let sky = Sky()
    private var eyes: [SCNNode] = []
    private let cursor = SCNNode()
    private let hand = HandTracker()
    private let handFilterX = OneEuro()
    private let handFilterY = OneEuro()
    private var tipHistory: [(time: Double, point: CGPoint)] = []
    private let voice = VoiceInput()
    private let motionManager = CMMotionManager()
    private var referenceQuaternion: simd_quatf?
    private var lastGoodCameraTransform = matrix_identity_float4x4
    private var hasGoodCameraTransform = false
    private var connectedMouse: GCMouse?
    private var mouseActive = false
    private let keyboard = Keyboard()
    private var menu: MainMenu!
    private var windows: [FloatingWindow] = []
    private var timer: Timer?
    private var intrinsics = simd_float3x3(1)
    private var imageSize = CGSize(width: 1920, height: 1440)
    private var needsRecenter = true
    private var savedEnvironment: VREnvironment?
    private var frameCount = 0

    // حالة الإدخال: الماوس يبقى في مكانه ولا يضغط إلا بالقرص
    private var mouse = CGPoint(x: 0.5, y: 0.5)
    private var mouseTarget = CGPoint(x: 0.5, y: 0.5)
    private var pinchAnchor: CGPoint?
    private var handSeen = Date.distantPast
    private var pinched = false
    private var touching = false
    private var pressed: Panel?
    private var hovered: Panel?
    private var pointerHit: Hit?
    private var pressPoint = CGPoint.zero
    private var lastPoint = CGPoint.zero
    private var scrolled = false
    private var gazeKey = ""
    private var gazeStart = Date()
    private var gazeFired = false
    private var flipped = false
    private var lastScrollTime: Double = 0
    private var scrollVelocity = CGPoint.zero
    private var inertiaLink: CADisplayLink?
    private var inertiaTarget: (panel: Panel, point: CGPoint)?
    private var inertiaVelocity = CGPoint.zero
    private var lastPinchScale: CGFloat = 1

    var gazeEnabled = false
    /// تعطيل الكاميرا بالكامل والاعتماد على الجيروسكوب فقط (مفيد في الظلام)
    var cameraDisabled = UserDefaults.standard.bool(forKey: "azawyCameraDisabled") {
        didSet {
            UserDefaults.standard.set(cameraDisabled, forKey: "azawyCameraDisabled")
            applyCameraMode()
        }
    }
    private var gyroLink: CADisplayLink?
    private var gyroPosition = simd_float3(0, 0, 0)
    var handEnabled = true
    var foregroundOcclusionEnabled = true {
        didSet { foregroundViews.forEach { $0.isHidden = !foregroundOcclusionEnabled || environment != .room || cameraDisabled } }
    }
    var stereo = false { didSet { view.setNeedsLayout() } }
    var curvedScreens = true {
        didSet { windows.forEach { $0.curved = curvedScreens; $0.layout() } }
    }
    var environment = VREnvironment.room {
        didSet {
            sky.show(environment)
            updateCameraLayers()
            foregroundViews.forEach { $0.isHidden = !foregroundOcclusionEnabled || environment != .room || cameraDisabled }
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
        content.backgroundColor = .black
        content.isOpaque = true
        scene.background.contents = UIColor.clear
        view.addSubview(content)

        for i in 0..<2 {
            let layer = CALayer()
            layer.contentsGravity = .resizeAspectFill
            layer.masksToBounds = true
            content.layer.insertSublayer(layer, at: 0) // دائماً خلف عروض المشهد
            cameraLayers.append(layer)

            let camera = SCNCamera()
            camera.zNear = 0.01
            camera.projectionDirection = .vertical
            let eye = SCNNode()
            eye.camera = camera
            eye.simdPosition = simd_float3(i == 0 ? -0.032 : 0.032, 0, 0)
            head.addChildNode(eye)
            eyes.append(eye)

            let v = SCNView()
            v.scene = scene
            v.pointOfView = eye
            v.backgroundColor = .clear
            v.isOpaque = false
            v.layer.isOpaque = false
            v.antialiasingMode = .none
            v.rendersContinuously = true
            v.isPlaying = true
            content.addSubview(v)
            views.append(v)
        }
        for _ in 0..<2 {
            let foreground = UIImageView()
            foreground.backgroundColor = .clear
            foreground.isOpaque = false
            foreground.layer.isOpaque = false
            foreground.contentMode = .scaleAspectFill
            foreground.clipsToBounds = true
            foreground.isUserInteractionEnabled = false
            foreground.isHidden = true
            content.addSubview(foreground)
            foregroundViews.append(foreground)
        }
        scene.rootNode.addChildNode(head)
        scene.rootNode.addChildNode(sky)

        let ball = SCNSphere(radius: 0.012)
        ball.firstMaterial?.lightingModel = .constant
        ball.firstMaterial?.diffuse.contents = UIColor.white
        ball.firstMaterial?.readsFromDepthBuffer = false
        cursor.geometry = ball
        cursor.renderingOrder = 100
        scene.rootNode.addChildNode(cursor)

        menu = MainMenu(controller: self)
        scene.rootNode.addChildNode(menu)

        // اللمس: يضغط مكان إصبعك، والسحب يمرر أو يحرك
        let touch = UILongPressGestureRecognizer(target: self, action: #selector(touched(_:)))
        touch.minimumPressDuration = 0
        touch.cancelsTouchesInView = false
        // الإصبع فقط: نقرات الماوس تأتي من GameController، فلا تُحسب مرتين
        touch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        touch.delegate = self
        view.addGestureRecognizer(touch)

        let twoPan = UIPanGestureRecognizer(target: self, action: #selector(twoFingerPan(_:)))
        twoPan.minimumNumberOfTouches = 2
        twoPan.maximumNumberOfTouches = 2
        twoPan.allowedScrollTypesMask = .all   // عجلة الماوس والتراك باد
        twoPan.cancelsTouchesInView = false
        twoPan.delegate = self
        view.addGestureRecognizer(twoPan)

        let pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(pinchChanged(_:)))
        pinchGesture.cancelsTouchesInView = false
        pinchGesture.delegate = self
        view.addGestureRecognizer(pinchGesture)

        applyProxy()

        hand.onUpdate = { [weak self] point, pinch in self?.handUpdate(point, pinch) }
        configureExternalMouse()
        startMotionFallback()
        try? AVAudioSession.sharedInstance().setCategory(.playback)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        session.delegate = self
        if cameraDisabled { applyCameraMode() } else { runARSession() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 45, repeats: true) { [weak self] _ in
            self?.windows.forEach { ($0 as? BrowserWindow)?.refresh() }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        content.frame = view.bounds
        let b = view.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<2 {
            let w = stereo ? b.width / 2 : b.width
            let r = CGRect(x: stereo ? CGFloat(i) * w : 0, y: 0, width: w, height: b.height)
            views[i].frame = r
            cameraLayers[i].frame = r
            views[i].isHidden = !stereo && i == 1
            foregroundViews[i].frame = r
            foregroundViews[i].isHidden = !foregroundOcclusionEnabled || environment != .room || cameraDisabled || (!stereo && i == 1)
        }
        // أبقِ طبقات الشخص فوق المشهد ثلاثي الأبعاد دائماً.
        foregroundViews.forEach { content.bringSubviewToFront($0) }
        updateCameraLayers()
        CATransaction.commit()
        eyes[0].simdPosition.x = stereo ? -0.032 : 0
        updateProjection()
    }

    /// طبقة الكاميرا الثانية تظهر فقط في وضع النظارة (كانت تظهر خطأً وتغطي الواجهة)
    private func updateCameraLayers() {
        guard cameraLayers.count == 2 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<2 {
            cameraLayers[i].isHidden = (!stereo && i == 1) || environment != .room || cameraDisabled
        }
        CATransaction.commit()
    }

    private func updateProjection() {
        let size = views[0].bounds.size
        guard size.width > 0, intrinsics[0][0] > 1 else { return }
        let scale = max(size.width / imageSize.width, size.height / imageSize.height)
        let focal = CGFloat(intrinsics[1][1]) * scale
        let fov = 2 * atan(size.height / 2 / focal) * 180 / .pi
        eyes.forEach { $0.camera?.fieldOfView = fov }
    }

    // MARK: الماوس الخارجي الحقيقي

    private func configureExternalMouse() {
        NotificationCenter.default.addObserver(self, selector: #selector(mouseConnected(_:)), name: .GCMouseDidConnect, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(mouseDisconnected(_:)), name: .GCMouseDidDisconnect, object: nil)
        GCMouse.mice().forEach { attachMouse($0) }
    }

    @objc private func mouseConnected(_ note: Notification) {
        guard let device = note.object as? GCMouse else { return }
        attachMouse(device)
    }

    @objc private func mouseDisconnected(_ note: Notification) {
        guard let device = note.object as? GCMouse else { return }
        if connectedMouse === device {
            connectedMouse = nil
            mouseActive = false
            pointerUp()
        }
    }

    private func attachMouse(_ device: GCMouse) {
        connectedMouse = device
        guard let input = device.mouseInput else { return }
        input.mouseMovedHandler = { [weak self] _, dx, dy in
            DispatchQueue.main.async {
                guard let self else { return }
                self.mouseActive = true
                self.handSeen = .distantPast
                let sensitivity: CGFloat = 0.0022
                self.mouseTarget.x = min(0.995, max(0.005, self.mouseTarget.x + CGFloat(dx) * sensitivity))
                self.mouseTarget.y = min(0.995, max(0.005, self.mouseTarget.y - CGFloat(dy) * sensitivity))
                self.updatePointer()
            }
        }
        input.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
            DispatchQueue.main.async {
                guard let self else { return }
                self.mouseActive = true
                self.handSeen = .distantPast
                if pressed { self.pointerDown(self.mouseRay) } else { self.pointerUp() }
            }
        }
        // عجلة الماوس: GCMouse لا يرسلها ضمن mouseMovedHandler؛ لها مسار مستقل.
        input.scroll.valueChangedHandler = { [weak self] _, dx, dy in
            DispatchQueue.main.async {
                guard let self else { return }
                self.mouseActive = true
                self.handSeen = .distantPast
                self.updatePointer()
                guard let target = self.pointerHit else { return }
                let scale: CGFloat = 150
                target.panel.onScroll?(CGFloat(dx) * scale, CGFloat(-dy) * scale, target.point)
            }
        }
    }

    private func runARSession() {
        let config = ARWorldTrackingConfiguration()
        // قناع الشخص مدعوم على أجهزة A12 فأحدث (ومنها iPhone 12 Pro Max).
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
            config.frameSemantics.insert(.personSegmentationWithDepth)
        }
        // دقة كاميرا أقل = حمل أقل
        if let format = ARWorldTrackingConfiguration.supportedVideoFormats
            .filter({ $0.imageResolution.width >= 1280 })
            .min(by: { $0.imageResolution.width < $1.imageResolution.width }) {
            config.videoFormat = format
        }
        session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    // MARK: وضع الجيروسكوب فقط (الكاميرا معطّلة)

    private func applyCameraMode() {
        updateCameraLayers()
        needsRecenter = true
        frameCount = 0
        if cameraDisabled {
            session.pause()
            gyroPosition = head.simdPosition
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cameraLayers.forEach { $0.contents = nil }
            CATransaction.commit()
            foregroundViews.forEach { $0.image = nil; $0.isHidden = true }
            // تتبع اليد يحتاج الكاميرا، فنفعّل التحديد بالنظر بدلاً منه
            gazeEnabled = true
            gyroLink?.invalidate()
            let link = CADisplayLink(target: self, selector: #selector(gyroTick))
            link.preferredFramesPerSecond = 60
            link.add(to: .main, forMode: .common)
            gyroLink = link
        } else {
            gyroLink?.invalidate()
            gyroLink = nil
            hasGoodCameraTransform = false
            referenceQuaternion = nil
            runARSession()
        }
    }

    @objc private func gyroTick() {
        guard cameraDisabled else { return }
        if let q = motionManager.deviceMotion?.attitude.quaternion {
            flipped = view.window?.windowScene?.interfaceOrientation == .landscapeLeft
            let device = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
            // محور Z للجيروسكوب (للأعلى) → محور Y في SceneKit، ثم تدوير الشاشة الأفقية
            let toScene = simd_quatf(angle: -.pi / 2, axis: simd_float3(1, 0, 0))
            let screen = simd_quatf(angle: flipped ? .pi / 2 : -.pi / 2, axis: simd_float3(0, 0, 1))
            var transform = simd_float4x4(toScene * device * screen)
            transform.columns.3 = simd_float4(gyroPosition, 1)
            head.simdTransform = transform
            sky.simdPosition = head.simdPosition
        }
        frameCount += 1
        if needsRecenter, frameCount > 15 { recenter() }
        updatePointer()
    }

    // MARK: الجيروسكوب في الإضاءة الضعيفة

    private func startMotionFallback() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryCorrectedZVertical)
    }

    // MARK: ARKit

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard !cameraDisabled else { return }
        // دعم مسك الهاتف أفقياً من الجهتين
        flipped = view.window?.windowScene?.interfaceOrientation == .landscapeLeft
        let roll = simd_float4x4(simd_quatf(angle: flipped ? .pi : 0, axis: simd_float3(0, 0, 1)))
        let cameraTransform: simd_float4x4
        switch frame.camera.trackingState {
        case .normal:
            cameraTransform = frame.camera.transform * roll
            lastGoodCameraTransform = cameraTransform
            hasGoodCameraTransform = true
            if let attitude = motionManager.deviceMotion?.attitude {
                let q = attitude.quaternion
                referenceQuaternion = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
            }
        case .limited, .notAvailable:
            // في الظلام قد تفقد ARKit تتبع المعالم البصرية؛ نحافظ على آخر موضع
            // ونستخدم اتجاه الجيروسكوب بدلاً من إعادة وضع النوافذ بعيداً.
            if hasGoodCameraTransform, let attitude = motionManager.deviceMotion?.attitude,
               let origin = referenceQuaternion {
                let delta = attitude.quaternion
                let current = simd_quatf(ix: Float(delta.x), iy: Float(delta.y), iz: Float(delta.z), r: Float(delta.w))
                let relative = current * origin.inverse
                var fallback = lastGoodCameraTransform
                let rotation = simd_float4x4(relative)
                fallback.columns.0 = rotation.columns.0
                fallback.columns.1 = rotation.columns.1
                fallback.columns.2 = rotation.columns.2
                cameraTransform = fallback
            } else {
                cameraTransform = hasGoodCameraTransform ? lastGoodCameraTransform : frame.camera.transform * roll
            }
        }
        head.simdTransform = cameraTransform
        sky.simdPosition = head.simdPosition
        intrinsics = frame.camera.intrinsics
        imageSize = frame.camera.imageResolution
        if flipped {
            intrinsics[2][0] = Float(imageSize.width) - intrinsics[2][0]
            intrinsics[2][1] = Float(imageSize.height) - intrinsics[2][1]
        }
        frameCount += 1
        if frameCount % 60 == 1 { updateProjection() }
        if needsRecenter, frameCount > 15 { recenter() }

        if environment == .room, frameCount % 3 == 0 {
            var image = CIImage(cvPixelBuffer: frame.capturedImage)
            if flipped { image = image.oriented(.down) }
            let shrink = min(1, 1280 / image.extent.width)
            image = image.transformed(by: CGAffineTransform(scaleX: shrink, y: shrink))
            if let cg = ciContext.createCGImage(image, from: image.extent) {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                cameraLayers.forEach { $0.contents = cg }
                CATransaction.commit()
            }
        }
        // تحديث قناع المقدمة بمعدل منخفض لتقليل الحمل؛ الشخص يظهر فوق الشاشات،
        // بينما تبقى بقية صورة الغرفة خلف المشهد كما كانت.
        if foregroundOcclusionEnabled, environment == .room, frameCount - lastForegroundFrame >= 2 {
            lastForegroundFrame = frameCount
            updateForegroundPerson(from: frame, flipped: flipped)
        }
        if handEnabled {
            hand.process(frame.capturedImage, orientation: flipped ? .down : .up)
        }
        // hit-testing ثلاثي الأبعاد لا يحتاج إلى 60 مرة/ثانية؛ 30Hz يقلل الحمل
        // مع بقاء حركة المؤشر سلسة، بينما أحداث الماوس تستدعي التحديث فوراً.
        updatePointer()
    }

    private func updateForegroundPerson(from frame: ARFrame, flipped: Bool) {
        guard let maskBuffer = frame.segmentationBuffer else {
            DispatchQueue.main.async { [weak self] in self?.foregroundViews.forEach { $0.image = nil; $0.isHidden = true } }
            return
        }
        var camera = CIImage(cvPixelBuffer: frame.capturedImage)
        var mask = CIImage(cvPixelBuffer: maskBuffer)
        if flipped { camera = camera.oriented(.down); mask = mask.oriented(.down) }
        let extent = camera.extent
        guard mask.extent.width > 0, mask.extent.height > 0 else { return }
        let sx = extent.width / mask.extent.width
        let sy = extent.height / mask.extent.height
        mask = mask.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: extent)
        guard let blend = CIFilter(name: "CIBlendWithMask") else { return }
        blend.setValue(camera, forKey: kCIInputImageKey)
        blend.setValue(clear, forKey: kCIInputBackgroundImageKey)
        blend.setValue(mask, forKey: kCIInputMaskImageKey)
        guard let output = blend.outputImage,
              let cg = ciContext.createCGImage(output, from: extent) else { return }
        let image = UIImage(cgImage: cg, scale: UIScreen.main.scale, orientation: .up)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.foregroundOcclusionEnabled, self.environment == .room else { return }
            self.foregroundViews.forEach { $0.image = image; $0.isHidden = false }
        }
    }

    // MARK: المؤشر

    private var gazeRay: Ray {
        Ray(origin: head.simdWorldPosition, dir: simd_normalize(head.simdWorldFront))
    }

    private var mouseRay: Ray {
        let px = Float(mouse.x * imageSize.width), py = Float((1 - mouse.y) * imageSize.height)
        let local = simd_float3((px - intrinsics[2][0]) / intrinsics[0][0],
                                -(py - intrinsics[2][1]) / intrinsics[1][1], -1)
        let dir = simd_act(head.simdWorldOrientation, local)
        return Ray(origin: head.simdWorldPosition, dir: simd_normalize(dir))
    }

    private func hit(_ ray: Ray) -> Hit? {
        let from = SCNVector3(ray.origin)
        let to = SCNVector3(ray.origin + ray.dir * 10)
        let results = scene.rootNode.hitTestWithSegment(from: from, to: to,
            options: [SCNHitTestOption.searchMode.rawValue: SCNHitTestSearchMode.all.rawValue,
                      SCNHitTestOption.backFaceCulling.rawValue: false])
        let sorted = results.filter { $0.node is Panel }.sorted {
            simd_distance(simd_float3($0.worldCoordinates), ray.origin) <
            simd_distance(simd_float3($1.worldCoordinates), ray.origin)
        }
        guard let r = sorted.first, let panel = r.node as? Panel else { return nil }
        let uv = r.textureCoordinates(withMappingChannel: 0)
        return Hit(panel: panel, point: panel.point(fromUV: uv), world: simd_float3(r.worldCoordinates))
    }

    private func updatePointer() {
        if touching { return }
        // حركة ناعمة: ثابتة عند الحركة الصغيرة وسريعة عند الكبيرة
        let d = hypot(mouseTarget.x - mouse.x, mouseTarget.y - mouse.y)
        let k = min(0.9, max(0.3, d * 12))
        mouse.x += (mouseTarget.x - mouse.x) * k
        mouse.y += (mouseTarget.y - mouse.y) * k

        let useGaze = gazeEnabled && Date().timeIntervalSince(handSeen) > 1
        let ray = useGaze ? gazeRay : mouseRay
        let target = hit(ray)
        cursor.simdPosition = target.map { $0.world - ray.dir * 0.01 } ?? ray.origin + ray.dir * 1.2
        cursor.isHidden = !(mouseActive || (handEnabled && Date().timeIntervalSince(handSeen) < 1.0) || gazeEnabled)
        cursor.opacity = useGaze || Date().timeIntervalSince(handSeen) < 0.5 ? 1 : 0.4

        pointerHit = target
        if hovered !== target?.panel { hovered?.hover(at: nil) }
        hovered = target?.panel
        target?.panel.hover(at: target?.point)

        if useGaze {
            gaze(target)
        } else {
            gazeKey = ""
            cursor.simdScale = simd_float3(repeating: pinched ? 0.6 : 1)
            if pinched { pointerMove(ray) }
        }
    }

    // MARK: الضغط والسحب (مشترك بين اليد واللمس)

    /// إذا أخطأ الضغط الأزرار بقليل نبحث حوله بمخروط صغير (يسهل ضغط أزرار الحواف)
    private func nearbyHit(_ ray: Ray) -> Hit? {
        let up = abs(ray.dir.y) > 0.95 ? simd_float3(1, 0, 0) : simd_float3(0, 1, 0)
        let u = simd_normalize(simd_cross(ray.dir, up))
        let v = simd_cross(ray.dir, u)
        let radius = tan(Float(5.0) * .pi / 180)
        for step in 0..<12 {
            let a = Float(step) * .pi / 6
            let dir = simd_normalize(ray.dir + (u * cos(a) + v * sin(a)) * radius)
            if let h = hit(Ray(origin: ray.origin, dir: dir)),
               h.panel.onDrag != nil || !h.panel.hotspots.isEmpty { return h }
        }
        return nil
    }

    private func pointerDown(_ ray: Ray) {
        guard let h = hit(ray) ?? nearbyHit(ray) else { return }
        pressed = h.panel
        pressPoint = h.point
        lastPoint = h.point
        scrolled = false
        h.panel.onDragBegan?(ray)
    }

    private func pointerMove(_ ray: Ray) {
        guard let pressed else { return }
        if pressed.onDrag != nil {
            pressed.onDrag?(ray)
        } else if let t = hit(ray), t.panel === pressed {
            if hypot(t.point.x - pressPoint.x, t.point.y - pressPoint.y) > 28 { scrolled = true }
            if scrolled, let scroll = pressed.onScroll {
                let dx = (lastPoint.x - t.point.x) * 1.5, dy = (lastPoint.y - t.point.y) * 1.5
                scroll(dx, dy, t.point)
                let now = CACurrentMediaTime()
                let dt = max(0.008, now - lastScrollTime)
                lastScrollTime = now
                let k = CGFloat(1 / 60 / dt)
                scrollVelocity = CGPoint(x: scrollVelocity.x * 0.6 + dx * k * 0.4, y: scrollVelocity.y * 0.6 + dy * k * 0.4)
                lastPoint = t.point
            }
        }
    }

    private func pointerUp() {
        if let pressed, pressed.onDrag == nil, !scrolled { pressed.click(at: pressPoint) }
        // تمرير بالقصور الذاتي بعد رفع الإصبع (كالمتصفح الحقيقي)
        if let pressed, scrolled, pressed.onScroll != nil,
           CACurrentMediaTime() - lastScrollTime < 0.08,
           hypot(scrollVelocity.x, scrollVelocity.y) > 4 {
            startInertia(panel: pressed, point: lastPoint, velocity: scrollVelocity)
        }
        scrollVelocity = .zero
        pressed = nil
    }

    // MARK: التمرير بالقصور الذاتي + التقريب + التمرير بإصبعين

    private func startInertia(panel: Panel, point: CGPoint, velocity: CGPoint) {
        stopInertia()
        inertiaTarget = (panel, point)
        inertiaVelocity = velocity
        let link = CADisplayLink(target: self, selector: #selector(inertiaTick))
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        inertiaLink = link
    }

    private func stopInertia() {
        inertiaLink?.invalidate()
        inertiaLink = nil
        inertiaTarget = nil
    }

    @objc private func inertiaTick() {
        guard let t = inertiaTarget else { stopInertia(); return }
        // الرسم 30 مرة/ثانية: كل خطوة تعادل إطارين
        inertiaVelocity.x *= 0.88
        inertiaVelocity.y *= 0.88
        if hypot(inertiaVelocity.x, inertiaVelocity.y) < 1 { stopInertia(); return }
        t.panel.onScroll?(inertiaVelocity.x * 2, inertiaVelocity.y * 2, t.point)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func twoFingerPan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            stopInertia()
            pressed = nil
        case .changed:
            let t = g.translation(in: view)
            g.setTranslation(.zero, in: view)
            guard let ray = screenRay(g.location(in: view)), let h = hit(ray) else { return }
            h.panel.onScroll?(-t.x * 1.6, -t.y * 1.6, h.point)
        case .ended:
            let v = g.velocity(in: view)
            guard let ray = screenRay(g.location(in: view)), let h = hit(ray), h.panel.onScroll != nil else { return }
            let vel = CGPoint(x: -v.x / 60 * 1.6, y: -v.y / 60 * 1.6)
            if hypot(vel.x, vel.y) > 4 { startInertia(panel: h.panel, point: h.point, velocity: vel) }
        default: break
        }
    }

    @objc private func pinchChanged(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            stopInertia()
            pressed = nil
            lastPinchScale = 1
        case .changed:
            let factor = g.scale / lastPinchScale
            lastPinchScale = g.scale
            guard let ray = screenRay(g.location(in: view)), let h = hit(ray) else { return }
            h.panel.onPinch?(factor, h.point)
        default: break
        }
    }

    /// تثبيت النظر على زر لمدة ثانية ونصف يضغطه
    private func gaze(_ target: Hit?) {
        guard gazeEnabled, pressed == nil, let target else {
            gazeKey = ""
            cursor.simdScale = simd_float3(repeating: 1)
            return
        }
        // فقط الأزرار، حتى لا يضغط على صفحات الويب من تلقاء نفسه
        let panel = target.panel
        guard let spot = panel.hotspots.first(where: { $0.rect.contains(target.point) }) else {
            gazeKey = ""
            cursor.simdScale = simd_float3(repeating: 1)
            return
        }
        let key = "\(ObjectIdentifier(panel).hashValue)-\(spot.rect)"
        if key != gazeKey {
            gazeKey = key
            gazeStart = Date()
            gazeFired = false
        }
        let progress = Float(Date().timeIntervalSince(gazeStart) / 1.5)
        cursor.simdScale = simd_float3(repeating: gazeFired ? 1 : 1 + min(progress, 1) * 1.5)
        if progress >= 1, !gazeFired {
            gazeFired = true
            spot.action()
        }
    }

    private func handUpdate(_ point: CGPoint?, _ pinch: Bool) {
        guard handEnabled, !touching, !mouseActive else { return }
        if let point {
            handSeen = Date()
            // المؤشر يطابق رأس الإصبع كما يظهر في الكاميرا (بدون تكبير للحركة)،
            // مع مرشح يزيل الارتجاف بدون تأخير ملحوظ.
            let now = CACurrentMediaTime()
            let p = CGPoint(x: min(0.99, max(0.01, handFilterX.filter(Double(point.x), at: now))),
                            y: min(0.99, max(0.01, handFilterY.filter(Double(point.y), at: now))))
            // أثناء القرص يبقى الماوس ثابتاً حتى تسحب بوضوح
            if let a = pinchAnchor {
                if hypot(p.x - a.x, p.y - a.y) > 0.05 { pinchAnchor = nil; mouseTarget = p }
            } else {
                mouseTarget = p
            }
            tipHistory.append((now, p))
            tipHistory.removeAll { now - $0.time > 0.5 }
        } else {
            handFilterX.reset(); handFilterY.reset(); tipHistory.removeAll()
        }
        if pinch == pinched { return }
        pinched = pinch
        if pinch {
            // رأس السبابة يتحرك نحو الإبهام أثناء القرص، فنضغط عند موضعه قبل لحظات
            let past = tipHistory.last(where: { CACurrentMediaTime() - $0.time >= 0.15 })?.point ?? mouse
            mouse = past
            mouseTarget = past
            pinchAnchor = past
            pointerDown(mouseRay)
        } else {
            pinchAnchor = nil
            pointerUp()
        }
    }

    private func screenRay(_ p: CGPoint) -> Ray? {
        let index = stereo && p.x > view.bounds.width / 2 ? 1 : 0
        let v = views[index]
        let q = view.convert(p, to: v)
        let near = simd_float3(v.unprojectPoint(SCNVector3(Float(q.x), Float(q.y), 0)))
        let far = simd_float3(v.unprojectPoint(SCNVector3(Float(q.x), Float(q.y), 1)))
        if simd_distance(near, far) < 0.0001 { return nil }
        return Ray(origin: near, dir: simd_normalize(far - near))
    }

    @objc private func touched(_ g: UILongPressGestureRecognizer) {
        let ray = screenRay(g.location(in: view))
        switch g.state {
        case .began:
            stopInertia()
            touching = true
            pressed = nil
            scrollVelocity = .zero
            lastScrollTime = CACurrentMediaTime()
            if let ray { pointerDown(ray) }
        case .changed:
            // إصبع ثانٍ = تقريب/تمرير بإصبعين، فنلغي الضغط الأول
            if g.numberOfTouches > 1 { pressed = nil; return }
            if let ray { pointerMove(ray) }
        case .ended:
            pointerUp()
            touching = false
        default:
            pressed = nil
            touching = false
        }
    }

    // MARK: ترتيب النوافذ

    func face(_ node: SCNNode) {
        let d = node.simdWorldPosition - head.simdWorldPosition
        // التفاف أفقي + ميلان للأعلى/الأسفل حتى تكون النافذة موجهة نحوك مباشرة
        // (كانت تلتفت أفقياً فقط، فتظهر مائلة عند وجودها فوق أو تحت مستوى عينيك)
        let pitch = max(-0.9, min(0.9, atan2(d.y, max(0.01, hypot(d.x, d.z)))))
        node.simdEulerAngles = simd_float3(pitch, atan2(-d.x, -d.z), 0)
    }

    private func place(_ node: SCNNode, distance: Float, y: Float, side: Float = 0) {
        var f = head.simdWorldFront
        f.y = 0
        f = simd_length(f) < 0.01 ? simd_float3(0, 0, -1) : simd_normalize(f)
        let right = simd_normalize(simd_cross(f, simd_float3(0, 1, 0)))
        node.simdPosition = head.simdWorldPosition + f * distance + right * side + simd_float3(0, y, 0)
        face(node)
    }

    /// وضع عنصر على قوس حولك: yaw زاوية أفقية (0 = أمامك)
    private func placeOnArc(_ node: SCNNode, yaw: Float, radius: Float, y: Float) {
        var f = head.simdWorldFront
        f.y = 0
        f = simd_length(f) < 0.01 ? simd_float3(0, 0, -1) : simd_normalize(f)
        let right = simd_normalize(simd_cross(f, simd_float3(0, 1, 0)))
        let dir = f * cos(yaw) + right * sin(yaw)
        node.simdPosition = head.simdWorldPosition + dir * radius + simd_float3(0, y, 0)
        face(node)
    }

    /// يرتب النوافذ في صف على قوس بزوايا محسوبة من عرض كل نافذة الحقيقي (مع شريطها) فلا تتداخل.
    /// النوافذ التي حرّكتها بيدك لا تُمسّ.
    func recenter() {
        needsRecenter = false
        let radius: Float = 1.45
        let gap: Float = 0.14
        let auto = windows.filter { !$0.immersive && !$0.userMoved }
        for w in windows where w.immersive { place(w, distance: 1.4, y: 0.05) }
        let spans = auto.map { ($0.footprintWidth + gap) / radius }
        let total = spans.reduce(0, +)
        var cursor = -total / 2
        for (i, w) in auto.enumerated() {
            placeOnArc(w, yaw: cursor + spans[i] / 2, radius: radius, y: 0.1)
            cursor += spans[i]
        }
        if !menu.userMoved {
            if auto.isEmpty {
                place(menu, distance: 1.2, y: 0)
            } else {
                // القائمة على يسار الصف، بزاوية تمنع تداخلها مع أول نافذة
                let menuSpan = (Float(menu.meters.width) + gap) / radius
                placeOnArc(menu, yaw: -total / 2 - menuSpan / 2, radius: radius, y: 0)
            }
        }
        if keyboard.parent != nil { placeKeyboard() }
    }

    func add(_ window: FloatingWindow) {
        window.curved = curvedScreens
        window.layout()
        if window.immersive {
            // الانتقال للمشهد المكاني: نخفي بقية النوافذ ونعتّم المحيط
            windows.forEach { $0.isHidden = true }
            menu.isHidden = true
            if savedEnvironment == nil { savedEnvironment = environment }
            if environment == .room { environment = .cinema }
            window.simdScale = simd_float3(repeating: 0.85)
        }
        windows.append(window)
        window.opacity = 0
        window.runAction(.fadeIn(duration: 0.45))
        scene.rootNode.addChildNode(window)
        recenter()
        if window.immersive {
            let grow = SCNAction.scale(to: 1, duration: 0.5)
            grow.timingMode = .easeOut
            window.runAction(grow)
        }
    }

    func didClose(_ window: FloatingWindow) {
        windows.removeAll { $0 === window }
        if window.immersive, !windows.contains(where: { $0.immersive }) {
            windows.forEach { $0.isHidden = false }
            menu.isHidden = false
            if let e = savedEnvironment { environment = e; savedEnvironment = nil }
        }
        if keyboard.target === window { keyboard.removeFromParentNode() }
        if windows.isEmpty, !menu.userMoved { place(menu, distance: 1.2, y: 0) }
    }

    /// الحاوية التي توضع فيها صفحات الويب (تستعملها النوافذ المنبثقة أيضاً)
    var browserHost: UIView { view.viewForBrowsers(below: content) }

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
        let alert = UIAlertController(title: "مراقب TikTok LIVE",
                                      message: "أدخل عنوان HTTPS لخادم Node.js الذي نشرته. مثال: https://your-name.duckdns.org",
                                      preferredStyle: .alert)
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
        let alert = UIAlertController(title: "بروكسي / VPN",
            message: "أدخل خادم SOCKS5 أو HTTP خاصاً بك. كل تصفح النوافذ سيمر عبره. (VPN كامل للنظام غير ممكن داخل تطبيق موقّع بحساب مجاني.)",
            preferredStyle: .alert)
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

    func closeAll() {
        Array(windows).forEach { $0.close() }
    }

    private func placeKeyboard() {
        if let t = keyboard.target, t.parent != nil {
            // تحت النافذة مباشرة (أسفل شريطها)، فلا تغطي أزرارها
            let drop = Float(t.meters.height) / 2 * t.simdScale.x + 0.42
            var pos = t.simdWorldPosition - simd_float3(0, drop, 0)
            let toHead = head.simdWorldPosition - pos
            pos += simd_float3(toHead.x, 0, toHead.z) * 0.2
            keyboard.simdWorldPosition = pos
            face(keyboard)
            keyboard.simdEulerAngles.x = -0.30
        } else {
            place(keyboard, distance: 0.72, y: -0.5)
            keyboard.simdEulerAngles.x = -0.30
        }
    }

    func toggleKeyboard(for window: BrowserWindow) {
        if keyboard.parent != nil, keyboard.target === window {
            keyboard.removeFromParentNode()
            return
        }
        showKeyboard(for: window)
    }

    func showKeyboard(for window: BrowserWindow) {
        keyboard.target = window
        if keyboard.parent != nil { return }
        scene.rootNode.addChildNode(keyboard)
        placeKeyboard()
    }

    /// يكتب كلامك في الحقل المحدد (اضغط على حقل البحث أولاً)
    func voiceInput(for window: BrowserWindow) {
        cursor.geometry?.firstMaterial?.diffuse.contents = UIColor.systemRed
        voice.listen { [weak window] text in window?.type(text) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.cursor.geometry?.firstMaterial?.diffuse.contents = UIColor.white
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
