import UIKit
import ARKit
import CoreMotion
import CoreImage

/// إطار موحّد تخرجه طبقة الحساسات في كل دورة تحديث
struct SensorFrame {
    let headTransform: simd_float4x4
    let intrinsics: simd_float3x3
    let imageSize: CGSize
    let flipped: Bool
    let frameCount: Int
    let cameraImage: CGImage?
    let pixelBuffer: CVPixelBuffer?
    let orientation: CGImagePropertyOrientation
}

/// طبقة الحساسات: الكاميرا + تتبع ARKit + حساس الحركة CoreMotion للظلام + قناع الشخص
final class SensorManager: NSObject, ARSessionDelegate {
    let session = ARSession()
    private let motionManager = CMMotionManager()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])

    private var gyroLink: CADisplayLink?
    private var gyroPosition = simd_float3(0, 0, 0)
    private var referenceQuaternion: simd_quatf?
    private var lastGoodCameraTransform = matrix_identity_float4x4
    private var hasGoodCameraTransform = false

    private(set) var intrinsics = simd_float3x3(1)
    private(set) var imageSize = CGSize(width: 1920, height: 1440)
    private(set) var flipped = false
    private(set) var frameCount = 0
    private var lastForegroundFrame = 0

    var cameraDisabled = false
    var isRoomVisible: () -> Bool = { true }
    var isForegroundOcclusionEnabled: () -> Bool = { true }
    var interfaceOrientation: () -> UIInterfaceOrientation? = { nil }

    /// يُستدعى مع كل إطار كاميرا/تتبع جديد من ARKit
    var onFrame: ((SensorFrame) -> Void)?
    /// يُستدعى في وضع الجيروسكوب فقط (الكاميرا معطّلة)
    var onGyroTick: ((simd_float4x4, Int) -> Void)?
    /// يُستدعى عند تحديث قناع الشخص من ARKit
    var onForegroundImage: ((UIImage?) -> Void)?

    override init() {
        super.init()
        session.delegate = self
    }

    // MARK: التشغيل والإيقاف

    func startMotionFallback() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryCorrectedZVertical)
    }

    func applyCameraMode(disabled: Bool, currentHeadPosition: simd_float3) {
        cameraDisabled = disabled
        frameCount = 0
        if disabled {
            session.pause()
            gyroPosition = currentHeadPosition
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

    func runARSession() {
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

    func stop() {
        gyroLink?.invalidate()
        gyroLink = nil
        session.pause()
        motionManager.stopDeviceMotionUpdates()
    }

    // MARK: وضع الجيروسكوب فقط (الكاميرا معطّلة / الظلام)

    @objc private func gyroTick() {
        guard cameraDisabled else { return }
        var transform: simd_float4x4?
        if let q = motionManager.deviceMotion?.attitude.quaternion {
            flipped = interfaceOrientation() == .landscapeLeft
            let device = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
            // محور Z للجيروسكوب (للأعلى) → محور Y في SceneKit، ثم تدوير الشاشة الأفقية
            let toScene = simd_quatf(angle: -.pi / 2, axis: simd_float3(1, 0, 0))
            let screen = simd_quatf(angle: flipped ? .pi / 2 : -.pi / 2, axis: simd_float3(0, 0, 1))
            var matrix = simd_float4x4(toScene * device * screen)
            matrix.columns.3 = simd_float4(gyroPosition, 1)
            transform = matrix
        }
        frameCount += 1
        if let transform {
            onGyroTick?(transform, frameCount)
        }
    }

    // MARK: ARSessionDelegate

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard !cameraDisabled else { return }
        // دعم مسك الهاتف أفقياً من الجهتين
        flipped = interfaceOrientation() == .landscapeLeft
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

        intrinsics = frame.camera.intrinsics
        imageSize = frame.camera.imageResolution
        if flipped {
            intrinsics[2][0] = Float(imageSize.width) - intrinsics[2][0]
            intrinsics[2][1] = Float(imageSize.height) - intrinsics[2][1]
        }

        frameCount += 1
        var cameraImage: CGImage?
        if isRoomVisible(), frameCount % 3 == 0 {
            var image = CIImage(cvPixelBuffer: frame.capturedImage)
            if flipped { image = image.oriented(.down) }
            let shrink = min(1, 1280 / image.extent.width)
            image = image.transformed(by: CGAffineTransform(scaleX: shrink, y: shrink))
            cameraImage = ciContext.createCGImage(image, from: image.extent)
        }

        // تحديث قناع المقدمة بمعدل منخفض لتقليل الحمل؛ الشخص يظهر فوق الشاشات،
        // بينما تبقى بقية صورة الغرفة خلف المشهد كما كانت.
        if isForegroundOcclusionEnabled(), isRoomVisible(), frameCount - lastForegroundFrame >= 2 {
            lastForegroundFrame = frameCount
            updateForegroundPerson(from: frame, flipped: flipped)
        }

        let sensorFrame = SensorFrame(
            headTransform: cameraTransform,
            intrinsics: intrinsics,
            imageSize: imageSize,
            flipped: flipped,
            frameCount: frameCount,
            cameraImage: cameraImage,
            pixelBuffer: frame.capturedImage,
            orientation: flipped ? .down : .up
        )
        onFrame?(sensorFrame)
    }

    private func updateForegroundPerson(from frame: ARFrame, flipped: Bool) {
        guard let maskBuffer = frame.segmentationBuffer else {
            DispatchQueue.main.async { [weak self] in self?.onForegroundImage?(nil) }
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
            guard let self, self.isForegroundOcclusionEnabled(), self.isRoomVisible() else { return }
            self.onForegroundImage?(image)
        }
    }
}
