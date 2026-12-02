import Foundation
import AVFAudio

/// Optional on-device recognition for received voice messages. The native
/// recognizer remains available if the local tools or model are absent.
struct MultilingualVoice {
    let decoder: URL
    let recognizer: URL
    let model: URL

    static var installed: Self? {
        let fm = FileManager.default
        func tool(_ name: String) -> URL? {
            ["/opt/homebrew/bin/", "/usr/local/bin/"].map { URL(fileURLWithPath: $0 + name) }
                .first { fm.isExecutableFile(atPath: $0.path) }
        }
        let model = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Codex Dictation Relay/Models/ggml-large-v3-turbo-q5_0.bin")
        guard fm.isReadableFile(atPath: model.path), let decoder = tool("ffmpeg"), let recognizer = tool("whisper-cli") else { return nil }
        return .init(decoder: decoder, recognizer: recognizer, model: model)
    }

    static let common = "ar de en es fr hi id it ja ko ms nl pl pt ru th tr uk vi yue zh".split(separator: " ").map(String.init)

    struct Result: Decodable {
        struct Language: Decodable { let language: String }
        struct Segment: Decodable { let text: String }
        let result: Language
        let transcription: [Segment]
    }

    private func run(_ executable: URL, _ arguments: [String]) async throws {
        try Task.checkCancellation()
        let task = Process()
        task.executableURL = executable
        task.arguments = arguments
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        do {
            while task.isRunning { try await Task.sleep(nanoseconds: 90_000_000) }
        } catch {
            if task.isRunning { task.terminate() }
            task.waitUntilExit()
            throw error
        }
        guard task.terminationStatus == 0 else { throw VoiceMessageIssue("Speech recognition is unavailable for the selected language.") }
    }

    func recognize(_ file: URL, language: Locale?) async throws -> (Locale, String) {
        let workspace = try VoiceMessageWorkspace()
        defer { withExtendedLifetime(workspace) {} }
        let wave = workspace.folder.appendingPathComponent("voice.wav")
        let output = workspace.folder.appendingPathComponent("result")
        try await run(decoder, ["-nostdin", "-v", "error", "-protocol_whitelist", "file,pipe", "-i", file.path,
                                "-map", "0:a:0", "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", wave.path])
        let audio = try AVAudioFile(forReading: wave)
        guard audio.length > 0 else { throw VoiceMessageIssue("The audio file is empty.") }
        let code = language.map { loc in
            loc.language.minimalIdentifier == "zh-HK" ? "yue" : loc.language.languageCode?.identifier ?? loc.identifier
        } ?? "auto"
        try await run(recognizer, ["-m", model.path, "-f", wave.path, "-l", code, "-oj", "-of", output.path])
        let data = try Data(contentsOf: output.appendingPathExtension("json"))
        let decoded = try JSONDecoder().decode(Result.self, from: data)
        let identified = decoded.result.language
        let words = decoded.transcription.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let separator = ["zh", "yue", "ja"].contains(identified) ? "" : " "
        let text = words.filter { !$0.isEmpty }.joined(separator: separator)
        guard !text.isEmpty, !identified.isEmpty, identified != "auto" else {
            throw VoiceMessageIssue("No speech recognized. Check the sender’s language.")
        }
        return (language ?? Locale(identifier: identified == "yue" ? "zh-HK" : identified), text)
    }
}
