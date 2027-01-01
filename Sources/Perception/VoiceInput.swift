import Speech
import AVFoundation

/// طبقة الإدراك الصوتي: تحويل الكلام العربي إلى نص
final class VoiceInput {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ar-SA"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var active = false

    func listen(seconds: Double = 5, done: @escaping (String) -> Void) {
        guard !active else { return }
        active = true
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                DispatchQueue.main.async {
                    guard status == .authorized, granted else { self?.active = false; return }
                    self?.start(seconds, done)
                }
            }
        }
    }

    private func start(_ seconds: Double, _ done: @escaping (String) -> Void) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try? session.setActive(true)
        let req = SFSpeechAudioBufferRecognitionRequest()
        request = req
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, let recognizer, recognizer.isAvailable else { active = false; return }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in req.append(buffer) }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); active = false; return }

        var text = ""
        var finished = false
        let finish = { [weak self] in
            guard !finished else { return }
            finished = true
            // أوقف المحرك وأزل tap في جميع مسارات الإنهاء، بما فيها أخطاء Speech.
            if self?.engine.isRunning == true { self?.engine.stop() }
            input.removeTap(onBus: 0)
            req.endAudio()
            self?.task?.cancel()
            self?.active = false
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(.playback)
            if !text.isEmpty { done(text) }
        }
        task = recognizer.recognitionTask(with: req) { result, error in
            DispatchQueue.main.async {
                if let result { text = result.bestTranscription.formattedString }
                if error != nil || result?.isFinal == true { finish() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            finish()
        }
    }
}
