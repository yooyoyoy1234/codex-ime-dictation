import Foundation

// Compile with the translator sources except RelayApp.swift. Pass an English
// test recording containing "station", e.g. a WhatsApp-format Ogg/Opus file.
// Requires installed English recognition and English → traditional Chinese translation.
@main enum ReceivedVoiceFileTest {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw VoiceMessageIssue("Pass an English test audio file.") }
        let input = URL(fileURLWithPath:CommandLine.arguments[1])
        let locale = Locale(identifier:"en-US")
        let text = try await VoiceMessageSpeech.transcribe(input,locale:locale)
        precondition(text.range(of:"station",options:.caseInsensitive) != nil, "The selected recording was not transcribed")
        let output = try await DraftTranslation.local(text,to:.init(name:"繁體中文（書面語）",code:"zh-Hant"),spokenLocale:locale)
        precondition(output.contains("站"),"Expected the station in the translated message")
        let location: URL
        do {
            let temp = try VoiceMessageWorkspace()
            location = temp.folder
            let perms = try FileManager.default.attributesOfItem(atPath:location.path)[.posixPermissions] as? NSNumber
            precondition(perms?.intValue == 0o700)
            try Data("fixture".utf8).write(to:location.appendingPathComponent("sample"))
            withExtendedLifetime(temp) {}
        }
        precondition(!FileManager.default.fileExists(atPath:location.path))
        print("Verified local voice-message transcription, reading-language translation and private file cleanup.")
    }
}
