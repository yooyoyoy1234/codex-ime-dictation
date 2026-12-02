import AppKit
import AVFoundation
import Speech

struct VoiceMessageIssue: LocalizedError {
    let key: String
    init(_ key: String) { self.key = key }
    var errorDescription: String? { RelayUI.text(key) }
}

final class VoiceMessageWorkspace: @unchecked Sendable {
    let folder: URL
    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("received-voice-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    deinit { try? FileManager.default.removeItem(at: folder) }
}

enum VoiceMessageSpeech {
    struct Recognition { let text: String; let confidence: Double }

    static func detect(_ url: URL) async throws -> Locale {
        var available = [Locale]()
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            available = await DictationTranscriber.installedLocales
            available += await SpeechTranscriber.installedLocales
        }
        #endif
        if available.isEmpty { available = await HoldSpeech.availableLocales }
        var groups = Set<String>(), candidates = [(Locale,SFSpeechRecognizer)]()
        for locale in available {
            let lang = locale.language
            let cantonese = lang.languageCode?.identifier == "yue" || lang.minimalIdentifier == "zh-HK"
            let group = cantonese ? "yue" : lang.languageCode?.identifier ?? locale.identifier
            guard !groups.contains(group), let r = await HoldSpeech.recognizer(for:locale),
                  r.isAvailable, r.supportsOnDeviceRecognition else { continue }
            groups.insert(group); candidates.append((locale,r))
        }
        let uncertain = VoiceMessageIssue("Choose the sender’s language and transcribe again.")
        guard !candidates.isEmpty else { throw uncertain }
        if candidates.count == 1 { return candidates[0].0 }
        try await HoldSpeech.requestRecognitionPermission()
        let file = try AVAudioFile(forReading:url), format = file.processingFormat
        let length = min(file.length,AVAudioFramePosition(format.sampleRate*8))
        guard length > 0, let pcm = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(length)) else { throw uncertain }
        try file.read(into: pcm, frameCount: AVAudioFrameCount(length))
        let workspace = try VoiceMessageWorkspace()
        let prefix = workspace.folder.appendingPathComponent("language.caf")
        do {
            let out = try AVAudioFile(forWriting:prefix,settings:format.settings,commonFormat:format.commonFormat,interleaved:format.isInterleaved)
            try out.write(from:pcm)
        }
        var scores = [(locale:Locale,score:Double)]()
        for (locale,recognizer) in candidates {
            try Task.checkCancellation()
            let request = await VoiceFileRequest()
            if let result = try? await request.run(prefix,recognizer:recognizer,local:true), !result.text.isEmpty {
                scores.append((locale,result.confidence))
            }
        }
        try Task.checkCancellation()
        scores.sort { $0.score > $1.score }
        guard let best = scores.first, best.score >= 0.48, best.score - (scores.dropFirst().first?.score ?? 0) >= 0.07 else { throw uncertain }
        return best.locale
    }

    static func transcribe(_ url: URL, locale: Locale, allowAppleService: Bool = false) async throws -> String {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw VoiceMessageIssue("Choose a local audio file.")
        }
        let audio: AVAudioFile
        do { audio = try AVAudioFile(forReading: url) } catch {
            throw VoiceMessageIssue("This audio format could not be opened. Choose an Opus, M4A or WAV audio file.")
        }
        guard audio.length > 0 else { throw VoiceMessageIssue("The audio file is empty.") }
        try Task.checkCancellation()
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            if SpeechTranscriber.isAvailable, let match = await SpeechTranscriber.supportedLocale(equivalentTo: locale),
               await SpeechTranscriber.installedLocales.contains(where: { $0.language.maximalIdentifier == match.language.maximalIdentifier }) {
                let module = SpeechTranscriber(locale: match, preset: .transcription)
                return try await analyze(audio, module: module) {
                    var text = ""
                    for try await item in module.results { if item.isFinal { text += String(item.text.characters) } }
                    return text
                }
            }
            if let match = await DictationTranscriber.supportedLocale(equivalentTo: locale),
               await DictationTranscriber.installedLocales.contains(where: { $0.language.maximalIdentifier == match.language.maximalIdentifier }) {
                let module = DictationTranscriber(locale: match, preset: .longDictation)
                return try await analyze(audio, module: module) {
                    var text = ""
                    for try await item in module.results { if item.isFinal { text += String(item.text.characters) } }
                    return text
                }
            }
        }
        #endif
        try await HoldSpeech.requestRecognitionPermission()
        guard let recognizer = await HoldSpeech.recognizer(for: locale), recognizer.isAvailable else {
            throw VoiceMessageIssue("Speech recognition is unavailable for the selected language.")
        }
        let local = recognizer.supportsOnDeviceRecognition
        guard local || allowAppleService else { throw AppleServiceNeeded() }
        let parts = try await readLegacy(audio, recognizer: recognizer, local: local)
        return try checked(parts.joined(separator: ["zh","yue","ja"].contains(locale.language.languageCode?.identifier ?? "") ? "" : " "))
    }

    struct AppleServiceNeeded: LocalizedError {
        var errorDescription: String? { RelayUI.text("This language needs Apple online speech recognition on this Mac.") }
    }

    private static func checked(_ text: String) throws -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw VoiceMessageIssue("No speech recognized. Check the sender’s language.") }
        return clean
    }

    #if compiler(>=6.2)
    @available(macOS 26.0, *)
    private static func analyze(_ file: AVAudioFile, module: any SpeechModule, collect: @escaping @Sendable () async throws -> String) async throws -> String {
        let analyzer = SpeechAnalyzer(modules: [module])
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            async let words = collect()
            do {
                try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
                return try checked(await words)
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
    }
    #endif

    // Older recognizers limit the duration of a request. Keep all frames, split
    // near a quiet boundary, and ignore only an explicit "no speech" segment.
    private static func readLegacy(_ file: AVAudioFile, recognizer: SFSpeechRecognizer, local: Bool) async throws -> [String] {
        let format = file.processingFormat
        let rate = format.sampleRate
        guard rate > 0, rate <= 384000 else { throw VoiceMessageIssue("The audio format is unsupported.") }
        let workspace = try VoiceMessageWorkspace()
        let slice = workspace.folder.appendingPathComponent("part.caf")
        var words: [String] = []
        while file.framePosition < file.length {
            try Task.checkCancellation()
            let start = file.framePosition
            let count = AVAudioFrameCount(min(AVAudioFramePosition(rate * 45), file.length - start))
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else {
                throw VoiceMessageIssue("Could not read the selected audio.")
            }
            try file.read(into: buffer, frameCount: count)
            guard buffer.frameLength > 0 else { throw VoiceMessageIssue("Could not read the selected audio.") }
            if file.framePosition < file.length, let data = buffer.floatChannelData?[0] {
                let hop = max(1, Int(rate * 0.03)), end = Int(buffer.frameLength)
                var split = end, best = Float.greatestFiniteMagnitude
                for pos in stride(from: max(0, end - Int(rate * 4)), to: end-hop, by: hop) {
                    var energy: Float = 0
                    for i in stride(from: pos, to: pos+hop, by: 4) { energy += abs(data[i * buffer.stride]) }
                    if energy <= best { best = energy; split = pos+hop/2 }
                }
                buffer.frameLength = AVAudioFrameCount(split)
                file.framePosition = start + AVAudioFramePosition(split)
            }
            do {
                let output = try AVAudioFile(forWriting: slice, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
                try output.write(from: buffer)
            }
            let recognition = await VoiceFileRequest()
            do {
                let text = try await recognition.run(slice, recognizer: recognizer, local: local).text
                if !text.isEmpty { words.append(text) }
            } catch let error as NSError where error.domain == "kAFAssistantErrorDomain" && error.code == 1110 { }
        }
        return words
    }
}

@MainActor private final class VoiceFileRequest {
    private var job: SFSpeechRecognitionTask?
    private var waiter: CheckedContinuation<VoiceMessageSpeech.Recognition, Error>?
    private var timeout: Task<Void, Never>?

    func run(_ url: URL, recognizer: SFSpeechRecognizer, local: Bool) async throws -> VoiceMessageSpeech.Recognition {
        try Task.checkCancellation()
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = local; request.shouldReportPartialResults = false
        request.taskHint = .dictation; request.addsPunctuation = true
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter = continuation
                job = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    let value: VoiceMessageSpeech.Recognition? = result.flatMap { value in
                        guard value.isFinal else { return nil }
                        let t = value.bestTranscription
                        let seconds = t.segments.reduce(0.0) { $0 + $1.duration }
                        let sum = t.segments.reduce(0.0) { $0 + Double($1.confidence)*$1.duration }
                        return .init(text:t.formattedString,confidence: seconds > 0 ? sum/seconds : 0)
                    }
                    Task { @MainActor in
                        if let value { self?.finish(.success(value)) }
                        else if let error { self?.finish(.failure(error)) }
                    }
                }
                timeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 100_000_000_000) } catch { return }
                    self?.finish(.failure(VoiceMessageIssue("Speech recognition timed out. Please try again.")))
                }
            }
        } onCancel: { Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) } }
    }
    private func finish(_ result: Result<VoiceMessageSpeech.Recognition, Error>) {
        guard let waiter else { return }
        self.waiter = nil; timeout?.cancel(); timeout = nil; job?.cancel(); job = nil
        waiter.resume(with: result)
    }
}
