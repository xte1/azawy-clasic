import UIKit
import SceneKit

/// نتيجة تقاطع شعاع الإدخال مع لوحة ثلاثية الأبعاد
struct Hit {
    let panel: Panel
    let point: CGPoint
    let world: simd_float3
}

/// طبقة العرض: المشهد ثلاثي الأبعاد، العرض العادي أو المزدوج (وضع النظارة)، خلفية الكاميرا، قناع الشخص، وفحص التصادم
final class SpatialRenderer {
    let scene = SCNScene()
    let content = UIView()
    let head = SCNNode()
    let sky = Sky()
    let cursor = SCNNode()

    private(set) var cameraLayers: [CALayer] = []
    private(set) var views: [SCNView] = []
    // طبقة مقدمة شفافة من قناع ARKit؛ تسمح بظهور الشخص أمام النوافذ الافتراضية.
    private(set) var foregroundViews: [UIImageView] = []
    private var eyes: [SCNNode] = []

    private var intrinsics = simd_float3x3(1)
    private var imageSize = CGSize(width: 1920, height: 1440)

    var stereo = false
    var cameraDisabled = false {
        didSet {
            updateCameraLayers()
            updateForegroundVisibility()
        }
    }
    var foregroundOcclusionEnabled = true {
        didSet { updateForegroundVisibility() }
    }
    var environment: VREnvironment = .room {
        didSet {
            sky.show(environment)
            updateCameraLayers()
            updateForegroundVisibility()
        }
    }

    func attach(to hostView: UIView) {
        content.backgroundColor = .black
        content.isOpaque = true
        scene.background.contents = UIColor.clear
        hostView.addSubview(content)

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
    }

    func addNode(_ node: SCNNode) {
        scene.rootNode.addChildNode(node)
    }

    // MARK: التخطيط ووضع النظارة

    func layout(in bounds: CGRect) {
        content.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<2 {
            let w = stereo ? bounds.width / 2 : bounds.width
            let r = CGRect(x: stereo ? CGFloat(i) * w : 0, y: 0, width: w, height: bounds.height)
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
    func updateCameraLayers() {
        guard cameraLayers.count == 2 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<2 {
            cameraLayers[i].isHidden = (!stereo && i == 1) || environment != .room || cameraDisabled
        }
        CATransaction.commit()
    }

    private func updateForegroundVisibility() {
        for i in 0..<foregroundViews.count {
            foregroundViews[i].isHidden = !foregroundOcclusionEnabled || environment != .room || cameraDisabled || (!stereo && i == 1)
        }
    }

    // MARK: تحديث الكاميرا والاتجاه ومجال الرؤية

    func updateHead(transform: simd_float4x4) {
        head.simdTransform = transform
        sky.simdPosition = head.simdPosition
    }

    func updateIntrinsics(_ intrinsics: simd_float3x3, imageSize: CGSize) {
        self.intrinsics = intrinsics
        self.imageSize = imageSize
    }

    func updateProjection() {
        guard let view0 = views.first else { return }
        let size = view0.bounds.size
        guard size.width > 0, intrinsics[0][0] > 1 else { return }
        // نفس قاعدة ملء الشاشة دون تمطيط: أكبر نسبة تكبير
        let scale = max(size.width / imageSize.width, size.height / imageSize.height)
        let focal = CGFloat(intrinsics[1][1]) * scale
        let fov = 2 * atan(size.height / 2 / focal) * 180 / .pi
        eyes.forEach { $0.camera?.fieldOfView = fov }
    }

    func updateCameraImage(_ cgImage: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cameraLayers.forEach { $0.contents = cgImage }
        CATransaction.commit()
    }

    func clearCameraAndForeground() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cameraLayers.forEach { $0.contents = nil }
        CATransaction.commit()
        foregroundViews.forEach { $0.image = nil; $0.isHidden = true }
    }

    func updateForegroundImage(_ image: UIImage?) {
        guard let image else {
            foregroundViews.forEach { $0.image = nil; $0.isHidden = true }
            return
        }
        guard foregroundOcclusionEnabled, environment == .room, !cameraDisabled else { return }
        for i in 0..<foregroundViews.count {
            foregroundViews[i].image = image
            foregroundViews[i].isHidden = !stereo && i == 1
        }
    }

    // MARK: الأشعة وفحص التصادم (Hit Testing)

    var gazeRay: Ray {
        Ray(origin: head.simdWorldPosition, dir: simd_normalize(head.simdWorldFront))
    }

    func mouseRay(normalizedPoint point: CGPoint) -> Ray {
        let px = Float(point.x * imageSize.width)
        let py = Float((1 - point.y) * imageSize.height)
        let local = simd_float3(
            (px - intrinsics[2][0]) / intrinsics[0][0],
            -(py - intrinsics[2][1]) / intrinsics[1][1],
            -1
        )
        let dir = simd_act(head.simdWorldOrientation, local)
        return Ray(origin: head.simdWorldPosition, dir: simd_normalize(dir))
    }

    func screenRay(from point: CGPoint, in hostView: UIView) -> Ray? {
        let index = stereo && point.x > hostView.bounds.width / 2 ? 1 : 0
        guard index < views.count else { return nil }
        let v = views[index]
        let q = hostView.convert(point, to: v)
        let near = simd_float3(v.unprojectPoint(SCNVector3(Float(q.x), Float(q.y), 0)))
        let far = simd_float3(v.unprojectPoint(SCNVector3(Float(q.x), Float(q.y), 1)))
        if simd_distance(near, far) < 0.0001 { return nil }
        return Ray(origin: near, dir: simd_normalize(far - near))
    }

    func hit(_ ray: Ray) -> Hit? {
        let from = SCNVector3(ray.origin)
        let to = SCNVector3(ray.origin + ray.dir * 10)
        let results = scene.rootNode.hitTestWithSegment(
            from: from,
            to: to,
            options: [
                SCNHitTestOption.searchMode.rawValue: SCNHitTestSearchMode.all.rawValue,
                SCNHitTestOption.backFaceCulling.rawValue: false
            ]
        )
        let sorted = results.filter { $0.node is Panel }.sorted {
            simd_distance(simd_float3($0.worldCoordinates), ray.origin) <
            simd_distance(simd_float3($1.worldCoordinates), ray.origin)
        }
        guard let r = sorted.first, let panel = r.node as? Panel else { return nil }
        let uv = r.textureCoordinates(withMappingChannel: 0)
        return Hit(panel: panel, point: panel.point(fromUV: uv), world: simd_float3(r.worldCoordinates))
    }

    /// إذا أخطأ الضغط الأزرار بقليل نبحث حوله بمخروط صغير (يسهل ضغط أزرار الحواف)
    func nearbyHit(_ ray: Ray) -> Hit? {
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

    // MARK: المؤشر ثلاثي الأبعاد

    func updateCursor(target: Hit?, ray: Ray, visible: Bool, opacity: CGFloat, scale: Float, color: UIColor = .white) {
        cursor.simdPosition = target.map { $0.world - ray.dir * 0.01 } ?? ray.origin + ray.dir * 1.2
        cursor.isHidden = !visible
        cursor.opacity = opacity
        cursor.simdScale = simd_float3(repeating: scale)
        cursor.geometry?.firstMaterial?.diffuse.contents = color
    }

    func setCursorColor(_ color: UIColor) {
        cursor.geometry?.firstMaterial?.diffuse.contents = color
    }
}
