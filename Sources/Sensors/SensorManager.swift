import UIKit
import ARKit
import AVFoundation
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

/// طبقة الحساسات:
/// 1. كاميرا الزاوية العريضة 0.5× (AVCaptureSession + CoreMotion) لمجال رؤية أكبر لليدين والقائمة
/// 2. أو وضع ARKit العادي 1× (تتبع 6-DOF + قناع الشخص + بديل CoreMotion في الظلام)
/// 3. أو وضع الجيروسكوب فقط عند إيقاف الكاميرا
final class SensorManager: NSObject, ARSessionDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = ARSession()
    private let motionManager = CMMotionManager()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])

    // كاميرا الزاوية العريضة 0.5×
    private var captureSession: AVCaptureSession?
    private let captureQueue = DispatchQueue(label: "ultrawide.capture", qos: .userInteractive)
    private var ultraWideDevice: AVCaptureDevice?
    private var ultraWideHorizontalFOV: Float = 110.0
    private var ultraWideRunning = false

    private var gyroLink: CADisplayLink?
    private var anchorPosition = simd_float3(0, 0, 0)
    private var referenceQuaternion: simd_quatf?
    private var lastGoodCameraTransform = matrix_identity_float4x4
    private var hasGoodCameraTransform = false

    private(set) var intrinsics = simd_float3x3(1)
    private(set) var imageSize = CGSize(width: 1920, height: 1440)
    private(set) var flipped = false
    private(set) var frameCount = 0
    private var lastForegroundFrame = 0

    /// هل يحتوي هذا الآيفون على كاميرا الزاوية العريضة الخلفية (0.5×)؟
    static var isUltraWideSupported: Bool {
        AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil
    }

    var cameraDisabled = false
    var ultraWideEnabled = SensorManager.isUltraWideSupported
    var isUsingUltraWide: Bool { !cameraDisabled && ultraWideEnabled && SensorManager.isUltraWideSupported }

    var isRoomVisible: () -> Bool = { true }
    var isForegroundOcclusionEnabled: () -> Bool = { true }
    var interfaceOrientation: () -> UIInterfaceOrientation? = { nil }

    /// يُستدعى مع كل إطار كاميرا/تتبع جديد (ARKit أو كاميرا الزاوية العريضة)
    var onFrame: ((SensorFrame) -> Void)?
    /// يُستدعى في وضع الجيروسكوب فقط (الكاميرا معطّلة)
    var onGyroTick: ((simd_float4x4, Int) -> Void)?
    /// يُستدعى عند تحديث قناع الشخص من ARKit
    var onForegroundImage: ((UIImage?) -> Void)?

    override init() {
        super.init()
        session.delegate = self
    }

    // MARK: التشغيل والتبديل بين الأوضاع

    func startMotionFallback() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryCorrectedZVertical)
    }

    func applyCameraMode(disabled: Bool, ultraWide: Bool, currentHeadPosition: simd_float3) {
        cameraDisabled = disabled
        ultraWideEnabled = ultraWide
        frameCount = 0
        anchorPosition = currentHeadPosition

        // أوقف أي جلسة سابقة قبل تشغيل الوضع الجديد لتفادي تعارض الكاميرا
        gyroLink?.invalidate()
        gyroLink = nil
        stopUltraWideCapture()
        session.pause()

        if disabled {
            let link = CADisplayLink(target: self, selector: #selector(gyroTick))
            link.preferredFramesPerSecond = 60
            link.add(to: .main, forMode: .common)
            gyroLink = link
        } else if ultraWide && SensorManager.isUltraWideSupported {
            onForegroundImage?(nil)
            startUltraWideCapture()
        } else {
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
        stopUltraWideCapture()
        session.pause()
        motionManager.stopDeviceMotionUpdates()
    }

    // MARK: حساب اتجاه الرأس عبر CoreMotion

    private func currentMotionTransform(flipped: Bool) -> simd_float4x4 {
        guard let q = motionManager.deviceMotion?.attitude.quaternion else {
            var identity = matrix_identity_float4x4
            identity.columns.3 = simd_float4(anchorPosition, 1)
            return identity
        }
        let device = simd_quatf(ix: Float(q.x), iy: Float(q.y), iz: Float(q.z), r: Float(q.w))
        // محور Z للجيروسكوب (للأعلى) → محور Y في SceneKit، ثم تدوير الشاشة الأفقية
        let toScene = simd_quatf(angle: -.pi / 2, axis: simd_float3(1, 0, 0))
        let screen = simd_quatf(angle: flipped ? .pi / 2 : -.pi / 2, axis: simd_float3(0, 0, 1))
        var matrix = simd_float4x4(toScene * device * screen)
        matrix.columns.3 = simd_float4(anchorPosition, 1)
        return matrix
    }

    // MARK: وضع الجيروسكوب فقط (الكاميرا معطّلة / الظلام)

    @objc private func gyroTick() {
        guard cameraDisabled else { return }
        flipped = interfaceOrientation() == .landscapeLeft
        let transform = currentMotionTransform(flipped: flipped)
        frameCount += 1
        onGyroTick?(transform, frameCount)
    }

    // MARK: كاميرا الزاوية العريضة 0.5× (AVCaptureSession)

    private func startUltraWideCapture() {
        guard let device = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) else {
            runARSession()
            return
        }
        ultraWideDevice = device
        ultraWideRunning = true

        captureQueue.async { [weak self] in
            guard let self, self.ultraWideRunning else { return }
            let cap = AVCaptureSession()
            cap.beginConfiguration()
            if cap.canSetSessionPreset(.hd1280x720) {
                cap.sessionPreset = .hd1280x720
            } else if cap.canSetSessionPreset(.high) {
                cap.sessionPreset = .high
            }

            guard let input = try? AVCaptureDeviceInput(device: device), cap.canAddInput(input) else {
                cap.commitConfiguration()
                DispatchQueue.main.async { self.runARSession() }
                return
            }
            cap.addInput(input)

            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
            ]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: self.captureQueue)
            guard cap.canAddOutput(output) else {
                cap.commitConfiguration()
                DispatchQueue.main.async { self.runARSession() }
                return
            }
            cap.addOutput(output)

            // إيقاف التكبير الرقمي وضمان أوسع زاوية ممكنة للعدسة
            if (try? device.lockForConfiguration()) != nil {
                device.videoZoomFactor = 1.0
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                device.unlockForConfiguration()
            }

            cap.commitConfiguration()
            self.ultraWideHorizontalFOV = max(60.0, min(135.0, device.activeFormat.videoFieldOfView))
            self.captureSession = cap
            cap.startRunning()
        }
    }

    private func stopUltraWideCapture() {
        ultraWideRunning = false
        guard let cap = captureSession else { return }
        captureSession = nil
        ultraWideDevice = nil
        captureQueue.async {
            if cap.isRunning { cap.stopRunning() }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard ultraWideRunning, !cameraDisabled,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        // تحويل مجال الرؤية الأفقي للعدسة العريضة إلى مصفوفة Intrinsics تقريبية دقيقة
        let hFovRad = ultraWideHorizontalFOV * .pi / 180.0
        let fx = Float(width) / max(0.01, 2.0 * tan(hFovRad / 2.0))
        let localIntrinsics = simd_float3x3(columns: (
            simd_float3(fx, 0, 0),
            simd_float3(0, fx, 0),
            simd_float3(Float(width) / 2.0, Float(height) / 2.0, 1)
        ))

        DispatchQueue.main.async { [weak self] in
            guard let self, self.ultraWideRunning, !self.cameraDisabled else { return }
            self.flipped = self.interfaceOrientation() == .landscapeLeft
            self.intrinsics = localIntrinsics
            self.imageSize = CGSize(width: width, height: height)
            let headTransform = self.currentMotionTransform(flipped: self.flipped)

            self.frameCount += 1
            var cameraImage: CGImage?
            if self.isRoomVisible(), self.frameCount % 2 == 0 {
                var image = CIImage(cvPixelBuffer: pixelBuffer)
                if self.flipped { image = image.oriented(.down) }
                let shrink = min(1, 1280 / max(1, image.extent.width))
                image = image.transformed(by: CGAffineTransform(scaleX: shrink, y: shrink))
                cameraImage = self.ciContext.createCGImage(image, from: image.extent)
            }

            let sensorFrame = SensorFrame(
                headTransform: headTransform,
                intrinsics: self.intrinsics,
                imageSize: self.imageSize,
                flipped: self.flipped,
                frameCount: self.frameCount,
                cameraImage: cameraImage,
                pixelBuffer: pixelBuffer,
                orientation: self.flipped ? .down : .up
            )
            self.onFrame?(sensorFrame)
        }
    }

    // MARK: ARSessionDelegate (الوضع العادي 1×)

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard !cameraDisabled, !ultraWideRunning else { return }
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
