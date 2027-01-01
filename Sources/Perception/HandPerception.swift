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

/// تصنيف إيماءة اليد المكتشفة
enum HandGesture {
    case none
    case openPalm    // كف مفتوح ← فتح القائمة وتثبيتها على اليد
    case closedFist  // قبضة مغلقة ← إغلاق القائمة
    case pointing    // سبابة تشير فقط ← النقر بالإصبع
}

/// بيانات يد واحدة مستخرجة من إطار الكاميرا
struct DetectedHand {
    let pointer: CGPoint        // طرف السبابة (0...1، الأصل أسفل اليسار)
    let palmCenter: CGPoint     // مركز الكف (0...1)
    let palmScale: CGFloat      // حجم الكف النسبي (بعد تصحيح نسبة العرض/الارتفاع)
    let pinchRatio: CGFloat     // نسبة المسافة بين الإبهام والسبابة إلى طول الكف
    let rawPinching: Bool       // هل الإبهام والسبابة متلامسان في هذا الإطار؟
    let gesture: HandGesture    // الإيماءة الحالية لليد
}

/// أحداث إدراك اليد الموحّدة المرسلة إلى طبقة الإدخال
enum HandEvent {
    case pinchBegan(CGPoint)
    case pinchEnded
    case fingerTap(CGPoint)
}

/// مخرجات معالجة اليد لإطار واحد
struct HandProcessingResult {
    var pointerTarget: CGPoint?
    var pointerEvent: HandEvent?
    var menuPalmTarget: CGPoint?
    var shouldOpenMenu = false
    var shouldCloseMenu = false
    var menuHoldingHand = false
    var tapProgress: Float = 0
    var pinchStrength: Float = 0
}

/// يحوّل بيانات اليدين الخام إلى:
/// 1. قرصة ثابتة بدون ارتعاش (معايرة بطول الكف + حدّي إعتاق 0.30/0.45 + تأكيد إطارين)
/// 2. فتح القائمة بكف مفتوح وإبقائها ملتصقة باليد وإغلاقها بقبضة مغلقة
/// 3. النقر المباشر بالإصبع (دفع سريع للأمام أو ثبات قصير عند الإشارة بالسبابة)
final class HandPointerStabilizer {
    private let pointerFilterX = OneEuro(minCutoff: 1.8, beta: 14)
    private let pointerFilterY = OneEuro(minCutoff: 1.8, beta: 14)
    private let palmFilterX = OneEuro(minCutoff: 1.4, beta: 10)
    private let palmFilterY = OneEuro(minCutoff: 1.4, beta: 10)

    // حالة القرص
    private var pinchAnchor: CGPoint?
    private var tipHistory: [(time: Double, point: CGPoint)] = []
    private var pinchOnStreak = 0
    private var pinchOffStreak = 0
    private var missingPinchFrames = 0
    private var smoothedPinchRatio: CGFloat = 1.0
    private(set) var isPinching = false
    private(set) var pinchStrength: Float = 0
    private(set) var lastSeen = Date.distantPast

    // حالة قائمة اليد (كف مفتوح ← فتح وتتبع، قبضة ← إغلاق)
    private var openPalmStreak = 0
    private var closedFistStreak = 0
    private(set) var isMenuOpen = false
    private var lastMenuPalm: CGPoint?

    // حالة النقر بالإصبع (دفع سريع للأمام أو تثبيت السبابة)
    private var lastTapTime: Double = 0
    private var dwellAnchor: CGPoint?
    private var dwellStart: Double = 0
    private var scaleHistory: [(time: Double, scale: CGFloat)] = []
    private(set) var tapProgress: Float = 0

    func process(hands: [DetectedHand], now: Double, fallbackPoint: CGPoint, fingerTapEnabled: Bool) -> HandProcessingResult {
        var result = HandProcessingResult()

        guard !hands.isEmpty else {
            pointerFilterX.reset()
            pointerFilterY.reset()
            tipHistory.removeAll()
            openPalmStreak = 0
            closedFistStreak = 0
            scaleHistory.removeAll()
            dwellAnchor = nil
            tapProgress = 0
            pinchStrength = 0
            // إذا اختفت اليد فجأة أثناء القرص، ننتظر عدة إطارات حتى لا ينقطع السحب
            if isPinching {
                missingPinchFrames += 1
                if missingPinchFrames > 3 {
                    isPinching = false
                    pinchAnchor = nil
                    missingPinchFrames = 0
                    result.pointerEvent = .pinchEnded
                }
            }
            return result
        }

        lastSeen = Date()
        missingPinchFrames = 0

        // اختيار يد القائمة ويد المؤشر عند وجود يد واحدة أو يدين
        let openHand = hands.first { $0.gesture == .openPalm }
        let fistHand = hands.first { $0.gesture == .closedFist }
        let menuHand: DetectedHand?
        let pointerHand: DetectedHand?

        if hands.count >= 2 {
            // مع يدين: إذا إحداهما مفتوحة أو مغلقة لإدارة القائمة، الأخرى تتولى التأشير والنقر
            if let openHand {
                menuHand = openHand
                pointerHand = hands.first { $0.palmCenter != openHand.palmCenter }
            } else if let fistHand, isMenuOpen {
                menuHand = fistHand
                pointerHand = hands.first { $0.palmCenter != fistHand.palmCenter }
            } else if isMenuOpen, let lastMenuPalm {
                // ثبّت اختيار يد القائمة كأقرب يد لآخر موضع معروف لها
                let closest = hands.min(by: {
                    hypot($0.palmCenter.x - lastMenuPalm.x, $0.palmCenter.y - lastMenuPalm.y) <
                    hypot($1.palmCenter.x - lastMenuPalm.x, $1.palmCenter.y - lastMenuPalm.y)
                })
                menuHand = closest
                pointerHand = hands.first { $0.palmCenter != closest?.palmCenter }
            } else {
                menuHand = hands.first
                pointerHand = hands.first
            }
        } else {
            let single = hands[0]
            menuHand = single
            pointerHand = single
        }

        // 1) معالجة فتح/إغلاق وتتبّع القائمة عبر الكف المفتوح والقبضة
        if let mh = menuHand {
            switch mh.gesture {
            case .openPalm:
                openPalmStreak += 1
                closedFistStreak = 0
                if openPalmStreak >= 4 {
                    let smoothed = CGPoint(
                        x: min(0.95, max(0.05, palmFilterX.filter(Double(mh.palmCenter.x), at: now))),
                        y: min(0.95, max(0.05, palmFilterY.filter(Double(mh.palmCenter.y), at: now)))
                    )
                    lastMenuPalm = smoothed
                    result.menuPalmTarget = smoothed
                    result.menuHoldingHand = true
                    if !isMenuOpen {
                        isMenuOpen = true
                        result.shouldOpenMenu = true
                    }
                }
            case .closedFist:
                closedFistStreak += 1
                openPalmStreak = 0
                if closedFistStreak >= 4 {
                    if isMenuOpen {
                        isMenuOpen = false
                        lastMenuPalm = nil
                        palmFilterX.reset()
                        palmFilterY.reset()
                        result.shouldCloseMenu = true
                    }
                }
            default:
                openPalmStreak = max(0, openPalmStreak - 1)
                closedFistStreak = max(0, closedFistStreak - 1)
                // إذا كانت القائمة مفتوحة ويد واحدة تتحرك بشكل مريح، أبقها تتبع الكف بسلاسة
                if isMenuOpen, let last = lastMenuPalm,
                   hypot(mh.palmCenter.x - last.x, mh.palmCenter.y - last.y) < 0.35,
                   mh.gesture != .pointing {
                    let smoothed = CGPoint(
                        x: min(0.95, max(0.05, palmFilterX.filter(Double(mh.palmCenter.x), at: now))),
                        y: min(0.95, max(0.05, palmFilterY.filter(Double(mh.palmCenter.y), at: now)))
                    )
                    lastMenuPalm = smoothed
                    result.menuPalmTarget = smoothed
                    result.menuHoldingHand = true
                }
            }
        }

        // 2) معالجة المؤشر والقرصة والنقر بالإصبع على يد المؤشر
        guard let ph = pointerHand else {
            tapProgress = 0
            pinchStrength = 0
            return result
        }

        // لا تفعّل القرص أو النقر عندما تكون اليد الوحيدة قبضة مغلقة
        if ph.gesture == .closedFist {
            pinchStrength = 0
            tapProgress = 0
            dwellAnchor = nil
            if isPinching {
                isPinching = false
                pinchAnchor = nil
                result.pointerEvent = .pinchEnded
            }
            return result
        }

        let p = CGPoint(
            x: min(0.99, max(0.01, pointerFilterX.filter(Double(ph.pointer.x), at: now))),
            y: min(0.99, max(0.01, pointerFilterY.filter(Double(ph.pointer.y), at: now)))
        )

        if let a = pinchAnchor {
            if hypot(p.x - a.x, p.y - a.y) > 0.035 {
                pinchAnchor = nil
                result.pointerTarget = p
            }
        } else {
            result.pointerTarget = p
        }

        tipHistory.append((now, p))
        tipHistory.removeAll { now - $0.time > 0.4 }

        // تنعيم نسبة القرص وحساب شدّته للمؤشر المرئي
        smoothedPinchRatio = smoothedPinchRatio * 0.45 + ph.pinchRatio * 0.55
        let clampedStrength = max(0, min(1, Float((0.75 - smoothedPinchRatio) / (0.75 - 0.30))))
        pinchStrength = (ph.gesture == .openPalm) ? 0 : clampedStrength
        result.pinchStrength = pinchStrength

        // لا تبدأ قرصة أثناء فتح الكف لإظهار القائمة
        let allowPinchStart = (ph.gesture != .openPalm)
        let wantPinch = isPinching ? (smoothedPinchRatio < 0.45) : (allowPinchStart && smoothedPinchRatio < 0.30)

        if wantPinch {
            pinchOnStreak += 1
            pinchOffStreak = 0
        } else {
            pinchOffStreak += 1
            pinchOnStreak = 0
        }

        // تأكيد بإطارين متتاليين لمنع النقرات الكاذبة والانقطاع المفاجئ
        if !isPinching, pinchOnStreak >= 2 {
            isPinching = true
            dwellAnchor = nil
            tapProgress = 0
            // نرجع 80ms فقط للحفاظ على الدقة دون القفز بعيداً عن الزر
            let past = tipHistory.last(where: { now - $0.time >= 0.08 })?.point ?? fallbackPoint
            pinchAnchor = past
            result.pointerTarget = past
            result.pointerEvent = .pinchBegan(past)
            return result
        } else if isPinching, pinchOffStreak >= 2 {
            isPinching = false
            pinchAnchor = nil
            result.pointerEvent = .pinchEnded
            return result
        }

        // 3) النقر المباشر بالإصبع (مفعّل فقط إذا كان الإعداد مفعّلاً ولم تكن اليد في حالة قرص)
        if fingerTapEnabled, !isPinching, ph.gesture == .pointing {
            // تتبع حجم الكف لاكتشاف الدفع السريع للأمام (poke)
            scaleHistory.append((now, ph.palmScale))
            scaleHistory.removeAll { now - $0.time > 0.35 }
            let cooldownReady = (now - lastTapTime) > 0.55

            if cooldownReady, let baseline = scaleHistory.first?.scale, baseline > 0.04,
               ph.palmScale / baseline >= 1.14 {
                lastTapTime = now
                dwellAnchor = nil
                tapProgress = 0
                scaleHistory.removeAll()
                result.pointerEvent = .fingerTap(p)
                return result
            }

            // أو التثبيت القصير (0.55 ثانية) أثناء الإشارة بالسبابة على زر أو صفحة
            if let anchor = dwellAnchor {
                if hypot(p.x - anchor.x, p.y - anchor.y) > 0.028 {
                    dwellAnchor = p
                    dwellStart = now
                    tapProgress = 0
                } else if cooldownReady {
                    let progress = Float((now - dwellStart) / 0.55)
                    tapProgress = min(1, max(0, progress))
                    if progress >= 1 {
                        lastTapTime = now
                        dwellAnchor = p
                        dwellStart = now + 0.35
                        tapProgress = 0
                        result.pointerEvent = .fingerTap(anchor)
                    }
                }
            } else {
                dwellAnchor = p
                dwellStart = now
                tapProgress = 0
            }
        } else {
            dwellAnchor = nil
            scaleHistory.removeAll()
            tapProgress = 0
        }

        result.tapProgress = tapProgress
        return result
    }

    func markMenuClosedExternally() {
        isMenuOpen = false
        lastMenuPalm = nil
        palmFilterX.reset()
        palmFilterY.reset()
    }

    func markLost() {
        lastSeen = .distantPast
    }
}

/// طبقة الإدراك: تتبع حتى يدين عبر Vision مع كشف دقيق للقرص، الكف المفتوح، القبضة، والإشارة بالسبابة
final class HandTracker {
    private let queue = DispatchQueue(label: "hand", qos: .userInteractive)
    private var busy = false
    private var previousPalmSizes: [CGFloat] = []
    /// قائمة الأيدي المكتشفة في الإطار الحالي
    var onUpdate: (([DetectedHand]) -> Void)?

    func process(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        guard !busy else { return }
        busy = true
        queue.async { [weak self] in
            guard let self else { return }
            let request = VNDetectHumanHandPoseRequest()
            request.maximumHandCount = 2
            try? VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation).perform([request])
            let aspect = CGFloat(CVPixelBufferGetWidth(buffer)) / CGFloat(max(1, CVPixelBufferGetHeight(buffer)))

            var detected: [DetectedHand] = []
            if let observations = request.results {
                for obs in observations {
                    if let hand = self.extractHand(from: obs, aspect: aspect) {
                        detected.append(hand)
                    }
                }
            }

            DispatchQueue.main.async {
                self.onUpdate?(detected)
                self.busy = false
            }
        }
    }

    private func extractHand(from obs: VNHumanHandPoseObservation, aspect: CGFloat) -> DetectedHand? {
        guard let all = try? obs.recognizedPoints(.all) else { return nil }

        func pt(_ name: VNHumanHandPoseObservation.JointName, minConfidence: Float = 0.25) -> CGPoint? {
            guard let p = all[name], p.confidence >= minConfidence else { return nil }
            return p.location
        }

        func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            hypot((a.x - b.x) * aspect, a.y - b.y)
        }

        // جمع نقاط الكف الأساسية لتقدير المركز والحجم بدقة حتى لو اختفى المعصم
        let wrist = pt(.wrist, minConfidence: 0.2)
        let indexMCP = pt(.indexMCP, minConfidence: 0.2)
        let middleMCP = pt(.middleMCP, minConfidence: 0.2)
        let ringMCP = pt(.ringMCP, minConfidence: 0.2)
        let littleMCP = pt(.littleMCP, minConfidence: 0.2)

        let palmPoints = [wrist, indexMCP, middleMCP, ringMCP, littleMCP].compactMap { $0 }
        guard palmPoints.count >= 2 else { return nil }
        let palmCenter = CGPoint(
            x: palmPoints.map(\.x).reduce(0, +) / CGFloat(palmPoints.count),
            y: palmPoints.map(\.y).reduce(0, +) / CGFloat(palmPoints.count)
        )

        // حجم الكف المرجعي (يعادل المسافة 0→9 في معمارية Vision Pro)
        var palmCandidates: [CGFloat] = []
        if let w = wrist, let m = middleMCP { palmCandidates.append(dist(w, m)) }
        if let w = wrist, let i = indexMCP { palmCandidates.append(dist(w, i)) }
        if let i = indexMCP, let l = littleMCP { palmCandidates.append(dist(i, l) * 1.35) }
        var palmScale = palmCandidates.max() ?? previousPalmSizes.last ?? 0.14
        palmScale = max(0.05, palmScale)

        // تنعيم خفيف لتجنب القفزات
        previousPalmSizes.append(palmScale)
        if previousPalmSizes.count > 5 { previousPalmSizes.removeFirst() }

        // فحص امتداد / انثناء الأصابع الأربعة (السبابة، الوسطى، البنصر، الخنصر)
        let fingers: [(VNHumanHandPoseObservation.JointName, VNHumanHandPoseObservation.JointName, VNHumanHandPoseObservation.JointName)] = [
            (.indexTip, .indexPIP, .indexMCP),
            (.middleTip, .middlePIP, .middleMCP),
            (.ringTip, .ringPIP, .ringMCP),
            (.littleTip, .littlePIP, .littleMCP)
        ]

        var extended = [false, false, false, false]
        var curled = [false, false, false, false]

        for (idx, f) in fingers.enumerated() {
            guard let tip = pt(f.0, minConfidence: 0.2),
                  let pip = pt(f.1, minConfidence: 0.2) else { continue }
            if let w = wrist {
                let dTip = dist(tip, w)
                let dPip = dist(pip, w)
                let dCenter = dist(tip, palmCenter)
                if dTip > dPip * 1.13 && dCenter > palmScale * 0.85 {
                    extended[idx] = true
                } else if dTip < dPip * 1.08 || dCenter < palmScale * 0.78 {
                    curled[idx] = true
                }
            } else if let mcp = pt(f.2, minConfidence: 0.2) {
                let dTip = dist(tip, mcp)
                let dPip = dist(pip, mcp)
                if dTip > dPip * 1.35 {
                    extended[idx] = true
                } else if dTip < dPip * 1.15 {
                    curled[idx] = true
                }
            }
        }

        let extendedCount = extended.filter { $0 }.count
        let curledCount = curled.filter { $0 }.count
        let otherCurledCount = [curled[1], curled[2], curled[3]].filter { $0 }.count

        // قياس المسافة بين الإبهام والسبابة مُعايرة بطول الكف
        let thumbTip = pt(.thumbTip, minConfidence: 0.25)
        let indexTip = pt(.indexTip, minConfidence: 0.25)
        let pointer = indexTip ?? pt(.indexDIP) ?? pt(.indexPIP) ?? palmCenter

        let pinchRatio: CGFloat
        if let thumb = thumbTip, let index = indexTip {
            pinchRatio = dist(index, thumb) / palmScale
        } else {
            pinchRatio = 1.0
        }

        let thumbExtended: Bool = {
            guard let thumb = thumbTip else { return false }
            if let iMCP = indexMCP, dist(thumb, iMCP) > palmScale * 0.48 {
                if let lMCP = littleMCP { return dist(thumb, lMCP) > palmScale * 0.85 }
                return true
            }
            return false
        }()

        // تصنيف الإيماءة بدقة لتطابق الكف المفتوح والقبضة المغلقة والإشارة بالسبابة
        let gesture: HandGesture
        if (extendedCount >= 4 || (extendedCount >= 3 && thumbExtended)) && pinchRatio > 0.55 {
            gesture = .openPalm
        } else if curledCount >= 3 && extendedCount == 0 {
            gesture = .closedFist
        } else if extended[0] && otherCurledCount >= 2 && pinchRatio > 0.48 {
            gesture = .pointing
        } else {
            gesture = .none
        }

        return DetectedHand(
            pointer: pointer,
            palmCenter: palmCenter,
            palmScale: palmScale,
            pinchRatio: pinchRatio,
            rawPinching: pinchRatio < 0.30,
            gesture: gesture
        )
    }
}
