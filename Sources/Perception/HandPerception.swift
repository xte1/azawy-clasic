import Foundation
import Vision
import CoreVideo
import ImageIO
import QuartzCore

/// مرشح One-Euro: يزيل الارتجاف عند البطء ولا يضيف تأخيراً عند الحركة السريعة
final class OneEuro {
    private let minCutoff: Double, beta: Double, dCutoff: Double
    private var x: Double?, dx = 0.0, t = 0.0

    init(minCutoff: Double = 1.5, beta: Double = 12, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    func reset() { x = nil; dx = 0 }

    private func alpha(_ cutoff: Double, _ dt: Double) -> Double {
        let tau = 1 / (2 * Double.pi * cutoff)
        return 1 / (1 + tau / dt)
    }

    func filter(_ value: Double, at time: Double) -> Double {
        guard let prev = x else { x = value; t = time; return value }
        let dt = max(1e-3, time - t)
        t = time
        let rate = (value - prev) / dt
        dx += alpha(dCutoff, dt) * (rate - dx)
        let cutoff = minCutoff + beta * abs(dx)
        let out = prev + alpha(cutoff, dt) * (value - prev)
        x = out
        return out
    }
}

/// حدث إدراك اليد بعد التنعيم ومنع ارتعاش القرص
enum HandEvent {
    case pinchBegan(CGPoint)
    case pinchEnded
}

/// يحوّل نقاط اليد الخام إلى مؤشر ثابت وقرصة موثوقة (تثبيت الموضع قبل القرص بـ 150ms)
final class HandPointerStabilizer {
    private let filterX = OneEuro()
    private let filterY = OneEuro()
    private var pinchAnchor: CGPoint?
    private var tipHistory: [(time: Double, point: CGPoint)] = []
    private(set) var isPinching = false
    private(set) var lastSeen = Date.distantPast

    func process(point: CGPoint?, pinch: Bool, now: Double, fallbackPoint: CGPoint) -> (target: CGPoint?, event: HandEvent?) {
        var newTarget: CGPoint?
        if let point {
            lastSeen = Date()
            // المؤشر يطابق رأس الإصبع كما يظهر في الكاميرا (بدون تكبير للحركة)،
            // مع مرشح يزيل الارتجاف بدون تأخير ملحوظ.
            let p = CGPoint(
                x: min(0.99, max(0.01, filterX.filter(Double(point.x), at: now))),
                y: min(0.99, max(0.01, filterY.filter(Double(point.y), at: now)))
            )
            // أثناء القرص يبقى الماوس ثابتاً حتى تسحب بوضوح
            if let a = pinchAnchor {
                if hypot(p.x - a.x, p.y - a.y) > 0.05 {
                    pinchAnchor = nil
                    newTarget = p
                }
            } else {
                newTarget = p
            }
            tipHistory.append((now, p))
            tipHistory.removeAll { now - $0.time > 0.5 }
        } else {
            filterX.reset()
            filterY.reset()
            tipHistory.removeAll()
        }

        if pinch == isPinching {
            return (newTarget, nil)
        }
        isPinching = pinch
        if pinch {
            // رأس السبابة يتحرك نحو الإبهام أثناء القرص، فنضغط عند موضعه قبل لحظات
            let past = tipHistory.last(where: { now - $0.time >= 0.15 })?.point ?? fallbackPoint
            pinchAnchor = past
            return (past, .pinchBegan(past))
        } else {
            pinchAnchor = nil
            return (newTarget, .pinchEnded)
        }
    }

    func markLost() {
        lastSeen = .distantPast
    }
}

/// طبقة الإدراك: تتبع اليد (مؤشر على رأس السبابة + قرصة مُعايرة بطول الكف وحدّي إعتاق لمنع الارتعاش)
final class HandTracker {
    private let queue = DispatchQueue(label: "hand")
    private var busy = false
    private var pinching = false
    /// النقطة بإحداثيات Vision (0...1، الأصل أسفل اليسار)
    var onUpdate: ((CGPoint?, Bool) -> Void)?

    func process(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        guard !busy else { return }
        busy = true
        queue.async { [weak self] in
            guard let self else { return }
            let request = VNDetectHumanHandPoseRequest()
            request.maximumHandCount = 1
            try? VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation).perform([request])
            let aspect = CGFloat(CVPixelBufferGetWidth(buffer)) / CGFloat(max(1, CVPixelBufferGetHeight(buffer)))
            var point: CGPoint?
            if let hand = request.results?.first,
               let all = try? hand.recognizedPoints(.all) {
                func get(_ n: VNHumanHandPoseObservation.JointName) -> CGPoint? {
                    guard let p = all[n], p.confidence > 0.2 else { return nil }
                    return p.location
                }
                func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
                    hypot((a.x - b.x) * aspect, a.y - b.y)
                }
                // المؤشر على رأس السبابة تماماً؛ ويعمل حتى لو كان الإبهام مخفياً (إصبع يشير فقط)
                let tip = get(.indexTip) ?? get(.indexDIP) ?? get(.indexPIP)
                if let tip {
                    point = tip
                    if let thumb = get(.thumbTip), let index = get(.indexTip) {
                        // القسمة على طول الكف حتى لا تتأثر النتيجة بقرب اليد أو بعدها
                        var palm: CGFloat = 0.14
                        if let k = get(.indexMCP) {
                            if let w = get(.wrist) { palm = dist(k, w) }
                            else if let l = get(.littleMCP) { palm = dist(k, l) * 1.4 }
                        }
                        let gap = dist(index, thumb) / max(0.04, palm)
                        // حدّان مختلفان لبدء القرص (0.38) وإنهائه (0.60) لمنع الارتعاش
                        self.pinching = self.pinching ? gap < 0.6 : gap < 0.38
                    } else {
                        self.pinching = false
                    }
                } else {
                    self.pinching = false
                }
            } else {
                self.pinching = false
            }
            let pinch = self.pinching
            DispatchQueue.main.async {
                self.onUpdate?(point, pinch)
                self.busy = false
            }
        }
    }
}
