import SceneKit

/// طبقة الحالة: قائمة النوافذ ومواقعها المكانية بالنسبة للمستخدم، الترتيب على قوس، والوضع الغامر
final class WindowManager {
    private(set) var windows: [FloatingWindow] = []
    private var savedEnvironment: VREnvironment?

    weak var renderer: SpatialRenderer?
    weak var menu: MainMenu?
    weak var keyboard: Keyboard?

    var needsRecenter = true
    var isMenuAttachedToHand = false
    var curvedScreens = true {
        didSet {
            windows.forEach {
                $0.curved = curvedScreens
                $0.layout()
            }
        }
    }

    var getEnvironment: () -> VREnvironment = { .room }
    var setEnvironment: (VREnvironment) -> Void = { _ in }

    // MARK: التوجيه والتموضع المكاني

    func face(_ node: SCNNode) {
        guard let head = renderer?.head else { return }
        let d = node.simdWorldPosition - head.simdWorldPosition
        // التفاف أفقي + ميلان للأعلى/الأسفل حتى تكون النافذة موجهة نحوك مباشرة
        let pitch = max(-0.9, min(0.9, atan2(d.y, max(0.01, hypot(d.x, d.z)))))
        node.simdEulerAngles = simd_float3(pitch, atan2(-d.x, -d.z), 0)
    }

    func place(_ node: SCNNode, distance: Float, y: Float, side: Float = 0) {
        guard let head = renderer?.head else { return }
        var f = head.simdWorldFront
        f.y = 0
        f = simd_length(f) < 0.01 ? simd_float3(0, 0, -1) : simd_normalize(f)
        let right = simd_normalize(simd_cross(f, simd_float3(0, 1, 0)))
        node.simdPosition = head.simdWorldPosition + f * distance + right * side + simd_float3(0, y, 0)
        face(node)
    }

    /// وضع عنصر على قوس حولك: yaw زاوية أفقية (0 = أمامك)
    func placeOnArc(_ node: SCNNode, yaw: Float, radius: Float, y: Float) {
        guard let head = renderer?.head else { return }
        var f = head.simdWorldFront
        f.y = 0
        f = simd_length(f) < 0.01 ? simd_float3(0, 0, -1) : simd_normalize(f)
        let right = simd_normalize(simd_cross(f, simd_float3(0, 1, 0)))
        let dir = f * cos(yaw) + right * sin(yaw)
        node.simdPosition = head.simdWorldPosition + dir * radius + simd_float3(0, y, 0)
        face(node)
    }

    /// فتح القائمة وتثبيتها على الكف المفتوح
    func openMenuOnHand(ray: Ray) {
        guard let menu else { return }
        isMenuAttachedToHand = true
        menu.userMoved = true
        menu.removeAllActions()
        menu.isHidden = false
        menu.opacity = 1
        let targetScale: Float = 0.52
        let targetPos = ray.origin + ray.dir * 0.68 + simd_float3(0, 0.03, 0)
        menu.simdWorldPosition = targetPos
        menu.simdScale = simd_float3(repeating: targetScale)
        face(menu)
    }

    /// تحديث موقع القائمة لتبقى ملتصقة بحركة اليد المفتوحة بسلاسة
    func updateMenuOnHand(ray: Ray) {
        guard let menu, isMenuAttachedToHand, !menu.isHidden else { return }
        let targetPos = ray.origin + ray.dir * 0.68 + simd_float3(0, 0.03, 0)
        menu.simdWorldPosition = simd_mix(menu.simdWorldPosition, targetPos, simd_float3(repeating: 0.28))
        let targetScale = simd_float3(repeating: Float(0.52))
        menu.simdScale = simd_mix(menu.simdScale, targetScale, simd_float3(repeating: 0.25))
        face(menu)
    }

    /// إغلاق القائمة عند إغلاق اليد (القبضة)
    func closeMenu() {
        guard let menu else { return }
        isMenuAttachedToHand = false
        menu.removeAllActions()
        menu.runAction(.sequence([
            .fadeOut(duration: 0.16),
            .run { node in node.isHidden = true }
        ]))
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
        if let menu, !menu.userMoved {
            isMenuAttachedToHand = false
            menu.isHidden = false
            menu.opacity = 1
            menu.simdScale = simd_float3(repeating: 1.0)
            if auto.isEmpty {
                place(menu, distance: 1.2, y: 0)
            } else {
                // القائمة على يسار الصف، بزاوية تمنع تداخلها مع أول نافذة
                let menuSpan = (Float(menu.meters.width) + gap) / radius
                placeOnArc(menu, yaw: -total / 2 - menuSpan / 2, radius: radius, y: 0)
            }
        }
        if keyboard?.parent != nil { placeKeyboard() }
    }

    // MARK: دورة حياة النوافذ

    func add(_ window: FloatingWindow) {
        window.curved = curvedScreens
        window.layout()
        if window.immersive {
            // الانتقال للمشهد المكاني: نخفي بقية النوافذ ونعتّم المحيط
            windows.forEach { $0.isHidden = true }
            menu?.isHidden = true
            if savedEnvironment == nil { savedEnvironment = getEnvironment() }
            if getEnvironment() == .room { setEnvironment(.cinema) }
            window.simdScale = simd_float3(repeating: 0.85)
        }
        windows.append(window)
        window.opacity = 0
        window.runAction(.fadeIn(duration: 0.45))
        renderer?.addNode(window)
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
            menu?.isHidden = false
            if let e = savedEnvironment {
                setEnvironment(e)
                savedEnvironment = nil
            }
        }
        if keyboard?.target === window { keyboard?.removeFromParentNode() }
        if let menu, windows.isEmpty, !menu.userMoved { place(menu, distance: 1.2, y: 0) }
    }

    func closeAll() {
        Array(windows).forEach { $0.close() }
    }

    func refreshBrowsers() {
        windows.forEach { ($0 as? BrowserWindow)?.refresh() }
    }

    // MARK: لوحة المفاتيح

    func placeKeyboard() {
        guard let keyboard, let head = renderer?.head else { return }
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
        guard let keyboard else { return }
        if keyboard.parent != nil, keyboard.target === window {
            keyboard.removeFromParentNode()
            return
        }
        showKeyboard(for: window)
    }

    func showKeyboard(for window: BrowserWindow) {
        guard let keyboard else { return }
        keyboard.target = window
        if keyboard.parent != nil { return }
        renderer?.addNode(keyboard)
        placeKeyboard()
    }
}
