import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import OSLog
import Speech

// A multichannel input can have a centre or loopback channel. A default
// surround-to-mono remap can pick that channel and discard both physical mics.
final class SpeechMicrophoneChannels {
    private let mono: AVAudioFormat
    private let candidates: [Int]
    private(set) var selected: Int
    private(set) var peak: Float = 0

    init?(format: AVAudioFormat, preferred: [Int]) {
        let count = Int(format.channelCount)
        guard count > 0, format.sampleRate > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else { return nil }
        let valid = preferred.filter { (0..<count).contains($0) }
        self.candidates = valid.isEmpty ? Array(0..<min(count, 2)) : valid
        self.selected = candidates[0]
        self.mono = mono
    }

    static func preferredPair(for node: AVAudioInputNode) -> [Int] {
        guard let unit = node.audioUnit else { return [] }
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                   kAudioUnitScope_Global, 0, &device, &size) == noErr else { return [] }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyPreferredChannelsForStereo,
                                                 mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var pair = [UInt32](repeating: 0, count: 2)
        size = UInt32(pair.count * MemoryLayout<UInt32>.size)
        let result = pair.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0.baseAddress!)
        }
        return result == noErr ? pair.filter { $0 > 0 }.map { Int($0) - 1 } : []
    }

    func microphoneBuffer(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard input.frameLength > 0, let channels = input.floatChannelData,
              input.format.sampleRate == mono.sampleRate,
              candidates.allSatisfy({ $0 < input.format.channelCount }) else { return nil }
        let frames = Int(input.frameLength), step = input.stride
        var currentPower: Float = 0, bestPower: Float = 0
        var best = selected
        for channel in candidates {
            var power: Float = 0
            var blockPeak: Float = 0
            let samples = channels[channel]
            for i in 0..<frames {
                let sample = samples[i * step]
                power += sample * sample
                blockPeak = max(blockPeak, abs(sample))
            }
            peak = max(peak, blockPeak)
            if channel == selected { currentPower = power }
            if power > bestPower { bestPower = power; best = channel }
        }
        // Keep channel gain and avoid switching between equally loud capsules.
        if bestPower > 4 * currentPower { selected = best }
        if input.format.channelCount == 1 { return input }
        guard let output = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: input.frameLength),
              let destination = output.floatChannelData?[0] else { return nil }
        output.frameLength = input.frameLength
        let source = channels[selected]
        if step == 1 { destination.update(from: source, count: frames) }
        else { for i in 0..<frames { destination[i] = source[i * step] } }
        return output
    }
}

// The input tap runs on an audio thread. Closing the feed waits for an in-flight
// append, then prevents later callbacks from touching the ended request.
private final class SpeechAudioFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var receivedFrames = false
    private var sawUsableFrames = false
    private var channels: SpeechMicrophoneChannels?

    init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }

    func install(on node: AVAudioInputNode, format: AVAudioFormat, channels: SpeechMicrophoneChannels) {
        self.channels = channels
        node.installTap(onBus: 0, bufferSize: 512, format: format) { [weak self] buffer, _ in
            guard let self, buffer.frameLength > 0 else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard let request = self.request, let mono = channels.microphoneBuffer(buffer) else { return }
            request.append(mono)
            self.receivedFrames = true
            self.sawUsableFrames = true
        }
    }

    func signal() -> (frames: Bool, peak: Float, channel: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (sawUsableFrames, channels?.peak ?? 0, (channels?.selected ?? 0) + 1)
    }

    func replaceRequest(with next: SFSpeechAudioBufferRecognitionRequest) {
        lock.lock()
        let old = request
        request = next
        receivedFrames = false
        lock.unlock()
        old?.endAudio()
    }

    @discardableResult
    func close() -> Bool {
        lock.lock()
        let openRequest = request
        request = nil
        let received = receivedFrames
        lock.unlock()
        openRequest?.endAudio()
        return received
    }
}

@MainActor
final class HoldSpeech {
    static let maximumDuration: TimeInterval = 60
    private static let finalWait: TimeInterval = 5
    private static let log = Logger(subsystem: "local.codexskills.dictationrelay", category: "Dictation")

    enum NoWords: LocalizedError {
        case noFrames, silent, quiet, notRecognized
        var title: String {
            switch self {
            case .noFrames: return "未收到音訊"
            case .silent: return "咪高峰冇訊號"
            case .quiet: return "咪高峰太細聲"
            case .notRecognized: return "未辨識到講話"
            }
        }
        var errorDescription: String? {
            switch self {
            case .noFrames: return "輸入裝置冇送到可用嘅錄音。"
            case .silent: return "錄音期間，所選咪高峰輸入冇可量度嘅聲音。"
            case .quiet: return "收到嘅聲音好細，未認到講話。請檢查咪高峰音量。"
            case .notRecognized: return "收到音訊，但語音辨識未認到字。可喺「我講」檢查語言。"
            }
        }
    }

    private struct Issue: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private final class Session {
        let id = UUID()
        let engine = AVAudioEngine()
        let recognizer: SFSpeechRecognizer
        var request = SFSpeechAudioBufferRecognitionRequest()
        let feed: SpeechAudioFeed
        let onDevice: Bool
        let onFailure: (Error) -> Void
        var task: SFSpeechRecognitionTask?
        var node: AVAudioInputNode?
        var observer: NSObjectProtocol?
        var deadline: Task<Void, Never>?
        var segment = 0
        var committed: [String] = []
        var lastWords = ""
        var isDraining = false
        var outcome: Result<String, Error>?
        var waiter: CheckedContinuation<String, Error>?

        init(recognizer: SFSpeechRecognizer, onFailure: @escaping (Error) -> Void) {
            self.recognizer = recognizer
            onDevice = recognizer.supportsOnDeviceRecognition
            self.onFailure = onFailure
            feed = SpeechAudioFeed(request)
        }
    }

    private var current: Session?

    static var availableLocales: [Locale] {
        SFSpeechRecognizer.supportedLocales().sorted { $0.identifier < $1.identifier }
    }

    static func recognizer(for locale: Locale) -> SFSpeechRecognizer? {
        func normalized(_ id: String) -> String { id.replacingOccurrences(of: "_", with: "-").lowercased() }
        let requested = normalized(locale.identifier)
        let key = ["yue", "yue-hk", "yue-hant-hk", "zh-hant-hk"].contains(requested) ? "zh-hk" : requested
        guard let supported = availableLocales.first(where: { normalized($0.identifier) == key }) else { return nil }
        return SFSpeechRecognizer(locale: supported)
    }

    static func usesOnDevice(locale: Locale) -> Bool {
        recognizer(for: locale)?.supportsOnDeviceRecognition == true
    }

    static func requestPermissions() async throws {
        var microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            microphoneAllowed = await AVCaptureDevice.requestAccess(for: .audio)
        }
        guard microphoneAllowed else {
            throw Issue("請喺「系統設定 → 私隱與保安 → 咪高峰」容許「聽寫翻譯」收音。")
        }
        try await requestRecognitionPermission()
    }

    static func requestRecognitionPermission() async throws {
        try Task.checkCancellation()
        var speech = SFSpeechRecognizer.authorizationStatus()
        if speech == .notDetermined {
            speech = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        guard speech == .authorized else {
            throw Issue("請喺「系統設定 → 私隱與保安 → 語音辨識」容許「聽寫翻譯」辨識講話。")
        }
        try Task.checkCancellation()
    }

    func begin(locale: Locale, onFailure: @escaping (Error) -> Void) throws {
        guard current == nil else { throw Issue("上一段語音仍在處理。") }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw Issue("請先容許咪高峰同語音辨識，再按住翻譯快捷鍵。")
        }
        guard let recognizer = Self.recognizer(for: locale), recognizer.isAvailable else {
            throw Issue("目前用唔到所選嘅語音辨識語言。請檢查語音設定或揀另一種語言。")
        }
        let s = Session(recognizer: recognizer, onFailure: onFailure)
        let input = s.engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate.isFinite, format.sampleRate > 0 else {
            throw Issue("未搵到可用嘅咪高峰。請喺系統聲音設定揀選輸入裝置。")
        }
        // AVAudioEngine normally exposes Float32. Preserve the original channel
        // layout when requesting Float32 on a device with another sample format.
        let tapFormat: AVAudioFormat
        if format.commonFormat == .pcmFormatFloat32 { tapFormat = format }
        else if let layout = format.channelLayout {
            tapFormat = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channelLayout: layout)
        } else if let standard = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: format.channelCount) {
            tapFormat = standard
        } else { throw Issue("未能讀取咪高峰嘅聲道格式。") }
        guard let channels = SpeechMicrophoneChannels(format: tapFormat, preferred: SpeechMicrophoneChannels.preferredPair(for: input)) else {
            throw Issue("未能選取咪高峰輸入聲道。")
        }
        configure(s.request, onDevice: s.onDevice)
        current = s
        s.feed.install(on: input, format: tapFormat, channels: channels)
        s.node = input
        s.engine.prepare()
        do {
            try s.engine.start()
        } catch {
            cancel()
            throw Issue("未能啟動咪高峰。\(error.localizedDescription)")
        }
        let id = s.id
        recognizer.queue = .main
        startRecognition(s)
        s.observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: s.engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.inputChanged(id) }
        }
        s.deadline = timer(seconds: Self.maximumDuration, id: id) { owner, live in owner.drain(live) }
    }

    private func configure(_ request: SFSpeechAudioBufferRecognitionRequest, onDevice: Bool) {
        request.taskHint = .dictation
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = onDevice
    }

    private func startRecognition(_ s: Session) {
        let id = s.id, segment = s.segment
        s.task = s.recognizer.recognitionTask(with: s.request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            Task { @MainActor [weak self] in
                self?.receive(id, segment: segment, text: text, final: final, error: error)
            }
        }
    }

    func end() async throws -> String {
        guard let s = current else { throw Issue("未有正在進行嘅語音輸入。") }
        guard s.waiter == nil else { throw Issue("正等候同一段語音完成辨識。") }
        if Task.isCancelled { cancel(); throw CancellationError() }
        if let result = s.outcome {
            current = nil
            return try result.get()
        }
        let id = s.id
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                s.waiter = continuation
                drain(s)
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.current?.id == id else { return }
                self.cancel()
            }
        }
    }

    func cancel() {
        guard let s = current else { return }
        current = nil
        stopInput(s)
        s.task?.cancel()
        s.task = nil
        let waiter = s.waiter
        s.waiter = nil
        waiter?.resume(throwing: CancellationError())
    }

    private func timer(seconds: TimeInterval, id: UUID,
                       action: @escaping @MainActor (HoldSpeech, Session) -> Void) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            catch { return }
            guard let self, let s = self.current, s.id == id, s.outcome == nil else { return }
            action(self, s)
        }
    }

    private func receive(_ id: UUID, segment: Int, text: String?, final: Bool, error: Error?) {
        guard let s = current, s.id == id, s.segment == segment, s.outcome == nil else { return }
        if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { s.lastWords = text }
        if final && !s.isDraining && !s.lastWords.isEmpty && error == nil {
            // A recognizer can finalize an utterance at a pause. Keep the microphone open
            // until key-up and recognize the next utterance as its own segment.
            s.committed.append(s.lastWords)
            s.lastWords = ""
            s.segment += 1
            guard !s.onDevice || s.recognizer.supportsOnDeviceRecognition else {
                finish(s, with: .failure(Issue("裝置端語音辨識已中斷。請重新錄音。")))
                return
            }
            let next = SFSpeechAudioBufferRecognitionRequest()
            configure(next, onDevice: s.onDevice)
            s.feed.replaceRequest(with: next)
            s.request = next
            startRecognition(s)
        } else if final {
            finish(s, with: bestResult(s))
        } else if let error {
            let ns = error as NSError
            Self.log.notice("Speech service returned \(ns.domain, privacy: .public) code \(ns.code, privacy: .public)")
            let noSpeech = ns.domain == "kAFAssistantErrorDomain" && ns.code == 1110
            if s.isDraining && (!s.lastWords.isEmpty || !s.committed.isEmpty || noSpeech || s.feed.signal().peak < 0.0001) {
                finish(s, with: bestResult(s))
            } else {
                finish(s, with: .failure(Issue("語音辨識中斷。\(error.localizedDescription)")))
            }
        }
    }

    private func inputChanged(_ id: UUID) {
        guard let s = current, id == s.id, s.outcome == nil, !s.isDraining else { return }
        finish(s, with: .failure(Issue("錄音期間輸入裝置有變。請再按住快捷鍵錄音。")))
    }

    private func bestResult(_ s: Session) -> Result<String, Error> {
        let pieces = s.committed + (s.lastWords.isEmpty ? [] : [s.lastWords])
        guard !pieces.isEmpty else {
            let signal = s.feed.signal()
            if !signal.frames { return .failure(NoWords.noFrames) }
            if signal.peak < 0.0001 { return .failure(NoWords.silent) }
            if signal.peak < 0.003 { return .failure(NoWords.quiet) }
            return .failure(NoWords.notRecognized)
        }
        let code = s.recognizer.locale.language.languageCode?.identifier ?? ""
        return .success(pieces.joined(separator: ["zh", "yue", "ja"].contains(code) ? "" : " "))
    }

    private func drain(_ s: Session) {
        guard !s.isDraining else { return }
        s.isDraining = true
        let hadAudio = stopInput(s)
        guard hadAudio || !s.lastWords.isEmpty else {
            finish(s, with: bestResult(s))
            return
        }
        // endAudio lets the recognizer finalize audio already supplied. On a slow service
        // preserve only an actual bestTranscription, never placeholder text.
        s.deadline = timer(seconds: Self.finalWait, id: s.id) { owner, live in
            owner.finish(live, with: owner.bestResult(live))
        }
    }

    @discardableResult
    private func stopInput(_ s: Session) -> Bool {
        s.deadline?.cancel()
        s.deadline = nil
        if let observer = s.observer { NotificationCenter.default.removeObserver(observer); s.observer = nil }
        if let node = s.node {
            s.engine.stop()
            node.removeTap(onBus: 0)
            s.node = nil
            let signal = s.feed.signal()
            let db = Int((20 * log10(max(0.000001, min(8, signal.peak)))).rounded())
            Self.log.notice("Microphone input \(signal.channel, privacy: .public) peak \(db, privacy: .public) dBFS")
        }
        return s.feed.close()
    }

    private func finish(_ s: Session, with result: Result<String, Error>) {
        guard current?.id == s.id, s.outcome == nil else { return }
        s.outcome = result
        stopInput(s)
        s.task?.cancel()
        s.task = nil
        if let waiter = s.waiter {
            current = nil
            s.waiter = nil
            waiter.resume(with: result)
        } else if case .failure(let error) = result {
            current = nil
            s.onFailure(error)
        }
        // An early final result stays available until the physical key is released.
    }
}
