import UIKit
import SceneKit
import GameController

/// طبقة الإدخال الموحّدة: اليد (قرصة + نقر بالإصبع + قائمة الكف) واللمس والماوس الخارجي والنظر
/// تستدعي نفس الدوال (press / move / release). لذلك إذا فشل تتبع اليد يبقى التطبيق صالحاً للاستخدام.
final class InputController: NSObject, UIGestureRecognizerDelegate {
    private weak var renderer: SpatialRenderer?
    private weak var hostView: UIView?

    private let handStabilizer = HandPointerStabilizer()
    private var connectedMouse: GCMouse?
    private var mouseActive = false

    // حالة المؤشر الموحّد
    private var mouse = CGPoint(x: 0.5, y: 0.5)
    private var mouseTarget = CGPoint(x: 0.5, y: 0.5)
    private var touching = false
    private var pressed: Panel?
    private var hovered: Panel?
    private var pointerHit: Hit?
    private var pressPoint = CGPoint.zero
    private var lastPoint = CGPoint.zero
    private var scrolled = false
    private var tapFlashUntil: Double = 0

    // التحديد بالنظر
    private var gazeKey = ""
    private var gazeStart = Date()
    private var gazeFired = false

    // التمرير بالقصور الذاتي والتقريب
    private var lastScrollTime: Double = 0
    private var scrollVelocity = CGPoint.zero
    private var inertiaLink: CADisplayLink?
    private var inertiaTarget: (panel: Panel, point: CGPoint)?
    private var inertiaVelocity = CGPoint.zero
    private var lastPinchScale: CGFloat = 1

    var gazeEnabled = false
    var handEnabled = true
    var fingerTapEnabled = true
    var voiceActive = false

    // أحداث إدارة القائمة باليد (كف مفتوح ← فتح وتتبع، قبضة ← إغلاق)
    var onOpenMenu: ((Ray) -> Void)?
    var onMoveMenu: ((Ray) -> Void)?
    var onCloseMenu: (() -> Void)?

    init(renderer: SpatialRenderer, hostView: UIView) {
        self.renderer = renderer
        self.hostView = hostView
        super.init()
    }

    deinit {
        cleanup()
    }

    func install() {
        installGestures()
        configureExternalMouse()
    }

    func cleanup() {
        NotificationCenter.default.removeObserver(self)
        stopInertia()
    }

    func markMenuDetached() {
        handStabilizer.markMenuClosedExternally()
    }

    // MARK: إيماءات اللمس

    private func installGestures() {
        guard let view = hostView else { return }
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
        twoPan.allowedScrollTypesMask = .all // عجلة الماوس والتراك باد
        twoPan.cancelsTouchesInView = false
        twoPan.delegate = self
        view.addGestureRecognizer(twoPan)

        let pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(pinchChanged(_:)))
        pinchGesture.cancelsTouchesInView = false
        pinchGesture.delegate = self
        view.addGestureRecognizer(pinchGesture)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func touched(_ g: UILongPressGestureRecognizer) {
        guard let renderer, let view = hostView else { return }
        let ray = renderer.screenRay(from: g.location(in: view), in: view)
        switch g.state {
        case .began:
            stopInertia()
            touching = true
            pressed = nil
            scrollVelocity = .zero
            lastScrollTime = CACurrentMediaTime()
            if let ray { press(ray: ray) }
        case .changed:
            // إصبع ثانٍ = تقريب/تمرير بإصبعين، فنلغي الضغط الأول
            if g.numberOfTouches > 1 { pressed = nil; return }
            if let ray { move(ray: ray) }
        case .ended:
            release()
            touching = false
        default:
            pressed = nil
            touching = false
        }
    }

    @objc private func twoFingerPan(_ g: UIPanGestureRecognizer) {
        guard let renderer, let view = hostView else { return }
        switch g.state {
        case .began:
            stopInertia()
            pressed = nil
        case .changed:
            let t = g.translation(in: view)
            g.setTranslation(.zero, in: view)
            guard let ray = renderer.screenRay(from: g.location(in: view), in: view),
                  let h = renderer.hit(ray) else { return }
            h.panel.onScroll?(-t.x * 1.6, -t.y * 1.6, h.point)
        case .ended:
            let v = g.velocity(in: view)
            guard let ray = renderer.screenRay(from: g.location(in: view), in: view),
                  let h = renderer.hit(ray), h.panel.onScroll != nil else { return }
            let vel = CGPoint(x: -v.x / 60 * 1.6, y: -v.y / 60 * 1.6)
            if hypot(vel.x, vel.y) > 4 { startInertia(panel: h.panel, point: h.point, velocity: vel) }
        default: break
        }
    }

    @objc private func pinchChanged(_ g: UIPinchGestureRecognizer) {
        guard let renderer, let view = hostView else { return }
        switch g.state {
        case .began:
            stopInertia()
            pressed = nil
            lastPinchScale = 1
        case .changed:
            let factor = g.scale / lastPinchScale
            lastPinchScale = g.scale
            guard let ray = renderer.screenRay(from: g.location(in: view), in: view),
                  let h = renderer.hit(ray) else { return }
            h.panel.onPinch?(factor, h.point)
        default: break
        }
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
            release()
        }
    }

    private func attachMouse(_ device: GCMouse) {
        connectedMouse = device
        guard let input = device.mouseInput else { return }
        input.mouseMovedHandler = { [weak self] _, dx, dy in
            DispatchQueue.main.async {
                guard let self else { return }
                self.mouseActive = true
                self.handStabilizer.markLost()
                let sensitivity: CGFloat = 0.0022
                self.mouseTarget.x = min(0.995, max(0.005, self.mouseTarget.x + CGFloat(dx) * sensitivity))
                self.mouseTarget.y = min(0.995, max(0.005, self.mouseTarget.y - CGFloat(dy) * sensitivity))
                self.updatePointer()
            }
        }
        input.leftButton.pressedChangedHandler = { [weak self] _, _, isPressed in
            DispatchQueue.main.async {
                guard let self, let renderer = self.renderer else { return }
                self.mouseActive = true
                self.handStabilizer.markLost()
                if isPressed {
                    self.press(ray: renderer.mouseRay(normalizedPoint: self.mouse))
                } else {
                    self.release()
                }
            }
        }
        // عجلة الماوس: GCMouse لا يرسلها ضمن mouseMovedHandler؛ لها مسار مستقل.
        input.scroll.valueChangedHandler = { [weak self] _, dx, dy in
            DispatchQueue.main.async {
                guard let self else { return }
                self.mouseActive = true
                self.handStabilizer.markLost()
                self.updatePointer()
                guard let target = self.pointerHit else { return }
                let scale: CGFloat = 150
                target.panel.onScroll?(CGFloat(dx) * scale, CGFloat(-dy) * scale, target.point)
            }
        }
    }

    // MARK: دخل تتبع اليد (قرصة + كف مفتوح/قبضة + نقر بالإصبع)

    func handleHandUpdate(hands: [DetectedHand]) {
        guard handEnabled, !touching, !mouseActive, let renderer else { return }
        let now = CACurrentMediaTime()
        let result = handStabilizer.process(
            hands: hands,
            now: now,
            fallbackPoint: mouse,
            fingerTapEnabled: fingerTapEnabled
        )

        // فتح / إغلاق / تتبع القائمة بالكف المفتوح والقبضة
        if result.shouldOpenMenu, let palm = result.menuPalmTarget {
            onOpenMenu?(renderer.mouseRay(normalizedPoint: palm))
        } else if result.menuHoldingHand, let palm = result.menuPalmTarget {
            onMoveMenu?(renderer.mouseRay(normalizedPoint: palm))
        }
        if result.shouldCloseMenu {
            onCloseMenu?()
        }

        // تحديث موقع المؤشر
        if let target = result.pointerTarget {
            mouseTarget = target
        }

        // تنفيذ القرص أو النقر المباشر بالإصبع عبر نفس دوال press / move / release
        switch result.pointerEvent {
        case .pinchBegan(let anchor):
            mouse = anchor
            mouseTarget = anchor
            press(ray: renderer.mouseRay(normalizedPoint: mouse))
        case .pinchEnded:
            release()
        case .fingerTap(let point):
            mouse = point
            mouseTarget = point
            let ray = renderer.mouseRay(normalizedPoint: point)
            press(ray: ray)
            release()
            tapFlashUntil = now + 0.18
        case .none:
            break
        }
    }

    // MARK: تحديث المؤشر والتحديد بالنظر

    func updatePointer() {
        guard !touching, let renderer else { return }
        // حركة ناعمة: ثابتة عند الحركة الصغيرة وسريعة عند الكبيرة
        let d = hypot(mouseTarget.x - mouse.x, mouseTarget.y - mouse.y)
        let k = min(0.9, max(0.32, d * 12))
        mouse.x += (mouseTarget.x - mouse.x) * k
        mouse.y += (mouseTarget.y - mouse.y) * k

        let handAge = Date().timeIntervalSince(handStabilizer.lastSeen)
        let useGaze = gazeEnabled && handAge > 1
        let ray = useGaze ? renderer.gazeRay : renderer.mouseRay(normalizedPoint: mouse)
        let target = renderer.hit(ray)
        let visible = mouseActive || (handEnabled && handAge < 1.0) || gazeEnabled
        let opacity: CGFloat = (useGaze || handAge < 0.5) ? 1 : 0.4

        pointerHit = target
        if hovered !== target?.panel { hovered?.hover(at: nil) }
        hovered = target?.panel
        target?.panel.hover(at: target?.point)

        let now = CACurrentMediaTime()
        if useGaze {
            let scale = updateGaze(target: target)
            let color: UIColor = voiceActive ? .systemRed : .white
            renderer.updateCursor(target: target, ray: ray, visible: visible, opacity: opacity, scale: scale, color: color)
        } else {
            gazeKey = ""
            let tapProg = handStabilizer.tapProgress
            let isFlashing = now < tapFlashUntil
            let scale: Float
            let color: UIColor
            if voiceActive {
                scale = 1.0
                color = .systemRed
            } else if handStabilizer.isPinching || isFlashing {
                scale = 0.65
                color = .systemGreen
            } else if tapProg > 0 {
                scale = 1.0 + tapProg * 0.7
                color = .systemYellow
            } else if handStabilizer.pinchStrength > 0.45 {
                scale = 1.0 - (handStabilizer.pinchStrength - 0.45) * 0.45
                color = .systemCyan
            } else {
                scale = 1.0
                color = .white
            }
            renderer.updateCursor(target: target, ray: ray, visible: visible, opacity: opacity, scale: scale, color: color)
            if handStabilizer.isPinching { move(ray: ray) }
        }
    }

    /// تثبيت النظر على زر لمدة ثانية ونصف يضغطه
    private func updateGaze(target: Hit?) -> Float {
        guard gazeEnabled, pressed == nil, let target else {
            gazeKey = ""
            return 1
        }
        // فقط الأزرار، حتى لا يضغط على صفحات الويب من تلقاء نفسه
        let panel = target.panel
        guard let spot = panel.hotspots.first(where: { $0.rect.contains(target.point) }) else {
            gazeKey = ""
            return 1
        }
        let key = "\(ObjectIdentifier(panel).hashValue)-\(spot.rect)"
        if key != gazeKey {
            gazeKey = key
            gazeStart = Date()
            gazeFired = false
        }
        let progress = Float(Date().timeIntervalSince(gazeStart) / 1.5)
        let scale: Float = gazeFired ? 1 : 1 + min(progress, 1) * 1.5
        if progress >= 1, !gazeFired {
            gazeFired = true
            spot.action()
        }
        return scale
    }

    // MARK: الدوال الموحدة للإدخال (press / move / release)

    func press(ray: Ray) {
        guard let renderer, let h = renderer.hit(ray) ?? renderer.nearbyHit(ray) else { return }
        pressed = h.panel
        pressPoint = h.point
        lastPoint = h.point
        scrolled = false
        h.panel.onDragBegan?(ray)
    }

    func move(ray: Ray) {
        guard let pressed, let renderer else { return }
        if pressed.onDrag != nil {
            pressed.onDrag?(ray)
        } else if let t = renderer.hit(ray), t.panel === pressed {
            if hypot(t.point.x - pressPoint.x, t.point.y - pressPoint.y) > 28 { scrolled = true }
            if scrolled, let scroll = pressed.onScroll {
                let dx = (lastPoint.x - t.point.x) * 1.5
                let dy = (lastPoint.y - t.point.y) * 1.5
                scroll(dx, dy, t.point)
                let now = CACurrentMediaTime()
                let dt = max(0.008, now - lastScrollTime)
                lastScrollTime = now
                let k = CGFloat(1 / 60 / dt)
                scrollVelocity = CGPoint(
                    x: scrollVelocity.x * 0.6 + dx * k * 0.4,
                    y: scrollVelocity.y * 0.6 + dy * k * 0.4
                )
                lastPoint = t.point
            }
        }
    }

    func release() {
        if let pressed, pressed.onDrag == nil, !scrolled {
            pressed.click(at: pressPoint)
        }
        // تمرير بالقصور الذاتي بعد رفع الإصبع (كالمتصفح الحقيقي)
        if let pressed, scrolled, pressed.onScroll != nil,
           CACurrentMediaTime() - lastScrollTime < 0.08,
           hypot(scrollVelocity.x, scrollVelocity.y) > 4 {
            startInertia(panel: pressed, point: lastPoint, velocity: scrollVelocity)
        }
        scrollVelocity = .zero
        pressed = nil
    }

    // MARK: التمرير بالقصور الذاتي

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
}
