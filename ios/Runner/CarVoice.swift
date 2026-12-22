import AVFoundation
import Flutter
import Speech

final class CarVoice: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = CarVoice()
    private var channel: FlutterMethodChannel?
    var changed: (([String: Any]?) -> Void)?
    private var templates: [String: Any]?
    private let speaker = AVSpeechSynthesizer()
    private let engine = AVAudioEngine()
    private var task: SFSpeechRecognitionTask?
    private var completion: FlutterResult?
    private var utterance: AVSpeechUtterance?
    private var listen = false
    private var language = "en-US"
    private var generation = 0
    private var tapped = false
    private var pause: DispatchWorkItem?

    func register(_ messenger: FlutterBinaryMessenger) {
        speaker.delegate = self
        let bridge = FlutterMethodChannel(name: "dev.blasto.vibe_app/car_voice", binaryMessenger: messenger)
        channel = bridge
        bridge.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { return result(nil) }
            let data = call.arguments as? [String: Any]
            switch call.method {
            case "templates":
                self.templates = data
                self.changed?(data)
                result("CarPlay · Siri")
            case "disconnect":
                self.finish(nil)
                self.templates = nil
                self.changed?(nil)
                result(nil)
            case "listen", "speak":
                guard self.completion == nil, let text = data?["text"] as? String else {
                    return result(nil)
                }
                self.completion = result
                self.language = data?["locale"] as? String == "es" ? "es-ES" : "en-US"
                self.listen = call.method == "listen"
                self.start(text)
            default: result(FlutterMethodNotImplemented)
            }
        }
    }

    func load() {
        guard let channel = channel else {
            changed?(nil)
            return
        }
        channel.invokeMethod("getTemplates", arguments: nil) { value in
            self.changed?(value as? [String: Any] ?? self.templates)
        }
    }

    func command(_ id: String, source: String, idea: String? = nil, done: @escaping (String) -> Void) {
        let fallback = NSLocalizedString("Open Blasto Vibe when parked.", comment: "")
        guard let channel = channel, templates != nil else { return done(fallback) }
        var args = ["command": id, "source": source]
        args["idea"] = idea
        channel.invokeMethod("voiceCommand", arguments: args) { done($0 as? String ?? fallback) }
    }

    private func start(_ text: String) {
        generation += 1
        let id = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 35) {
            if id == self.generation { self.finish(nil) }
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
            try session.setActive(true)
            let phrase = AVSpeechUtterance(string: text)
            phrase.voice = AVSpeechSynthesisVoice(language: language)
            utterance = phrase
            speaker.speak(phrase)
        } catch { finish(nil) }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish phrase: AVSpeechUtterance) {
        guard utterance === phrase else { return }
        guard listen else { return finish("ok") }
        let id = generation
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard self.generation == id else { return }
                guard status == .authorized else { return self.finish(nil) }
                let granted: (Bool) -> Void = { allowed in
                    DispatchQueue.main.async {
                        guard self.generation == id else { return }
                        if allowed { self.record(id) } else { self.finish(nil) }
                    }
                }
                if #available(iOS 17, *) {
                    AVAudioApplication.requestRecordPermission(completionHandler: granted)
                } else {
                    AVAudioSession.sharedInstance().requestRecordPermission(granted)
                }
            }
        }
    }

    private func record(_ id: Int) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.isAvailable else { return finish(nil) }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers])
            try session.setActive(true)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { return finish(nil) }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }
            tapped = true
            try engine.start()
            task = recognizer.recognitionTask(with: request) { result, error in
                DispatchQueue.main.async {
                    guard self.generation == id else { return }
                    if let result = result, result.isFinal {
                        self.finish(result.bestTranscription.formattedString)
                    } else if error != nil {
                        self.finish(nil)
                    } else if result != nil && self.tapped {
                        self.pause?.cancel()
                        let pause = DispatchWorkItem {
                            guard self.generation == id, self.tapped else { return }
                            self.stopRecording()
                            request.endAudio()
                        }
                        self.pause = pause
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: pause)
                    }
                }
            }
        } catch { finish(nil) }
    }

    private func stopRecording() {
        pause?.cancel()
        pause = nil
        if tapped {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
    }

    private func finish(_ value: String?) {
        guard let done = completion else { return }
        generation += 1
        completion = nil
        utterance = nil
        speaker.stopSpeaking(at: .immediate)
        stopRecording()
        task?.cancel()
        task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        done(value)
    }
}
