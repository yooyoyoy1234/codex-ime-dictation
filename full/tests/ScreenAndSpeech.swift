import AppKit
import Foundation

// Run without arguments for OCR and context isolation. The optional semantic cases use
// synthetic text; pass --account to exercise the account fallback when local editing is unavailable.
@main
enum ScreenAndSpeechTest {
    @MainActor static func japaneseForm(_ url: URL) async throws {
        let data = try Data(contentsOf: url)
        guard let decoder = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(decoder, 0, nil) else { fatalError("Unreadable form fixture") }
        var result: CVPixelBuffer?
        let width = image.width, height = image.height
        precondition(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &result) == kCVReturnSuccess)
        let pixel = result!
        CVPixelBufferLockBaseAddress(pixel, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(pixel, [])

        let rows = try await ScreenReader().lines(in: pixel)
        let expected = [["出発駅", "東京駅"], ["到着駅", "大阪駅"], ["予約番号", "AB-317"]]
        precondition(rows.count == 6, "Six independent fields expected")
        for (index, pair) in expected.enumerated() {
            let left = rows.first { $0.text == pair[0] }, right = rows.first { $0.text == pair[1] }
            guard let left, let right else { fatalError("Incorrect Japanese OCR in row " + String(index + 1)) }
            precondition(left.box.maxX < right.box.minX && abs(left.box.midY - right.box.midY) < 0.04, "Mixed columns")
            precondition(abs(left.box.midY - [0.83, 0.53, 0.22][index]) < 0.10, "Incorrect row position")
        }
        for label in ["出発駅", "到着駅", "東京駅", "大阪駅"] {
            precondition(DraftTranslation.screenSource(label)?.language.languageCode?.identifier == "ja", "Short label: " + label)
        }
        print("PASS six Japanese form cells, row/column positions and kanji-only source detection")
    }

    static func fixture(_ text: String) throws -> Data {
        let image = NSImage(size: NSSize(width: 980, height: 120))
        image.lockFocus()
        NSColor.white.setFill(); NSBezierPath(rect: NSRect(x: 0, y: 0, width: 980, height: 120)).fill()
        (text as NSString).draw(at: NSPoint(x: 26, y: 32),
            withAttributes: [.font: NSFont.systemFont(ofSize: 38), .foregroundColor: NSColor.black])
        image.unlockFocus()
        return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    }

    static func main() async throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--japanese-form" {
            _ = await MainActor.run { NSApplication.shared }
            try await japaneseForm(URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        let place = SpeechWindow(process: 54, number: 1, document: nil, title: 2)
        let other = SpeechWindow(process: 54, number: 2, document: nil, title: 2)
        var memory = RecentSpeech()
        memory.remember("第一句。上一句。", in: place, now: 10)
        precondition(memory.previous(in: place, now: 11) == "上一句。")
        precondition(memory.previous(in: other, now: 12) == nil)
        precondition(memory.previous(in: place, now: 13) == nil)
        memory.remember("Most recent sentence.", in: place, now: 20)
        precondition(memory.previous(in: place, now: 320) == nil)
        memory.remember("Private sentence.", in: place, now: 330)
        precondition(memory.previous(in: nil, now: 331) == nil)
        let plain = TranslationInput(text: "Selected label", target: "Japanese")
        let raw = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        precondition(!raw.contains("previousUtterance") && !raw.contains("spokenLocale"))
        let hk = Locale(identifier: "zh-HK")
        func prepared(_ text: String) -> String {
            SpeechRevision.preparedText(TranslationInput(text: text, target: "Japanese", previousUtterance: "講緊日文文法同語境。"), spoken: hk)
        }
        precondition(prepared("日文嘅雨景。") == "日文嘅語境。")
        precondition(prepared("日本人嘅雨景，我想影相。") == "日本人嘅雨景，我想影相。")
        precondition(prepared("口語嘅雨景，仲有窗外嘅雨景。") == "口語嘅語境，仲有窗外嘅雨景。")
        precondition(!SpeechRevision.isSuitable("師兄、個功能而家用得喇。", original: "師兄，個功能而家用得喇。",
                    prepared: "師兄，個功能而家用得喇。", code: "ja", sameLanguage: false))
        let neutral = "師兄，你而家做緊嘢呀？"
        let sample = TranslationInput(text: neutral, target: "Japanese", spokenLocale: "zh-HK", tone: .polite)
        precondition(!SpeechRevision.isSuitable("仕事をさせられているんですね。", original: neutral, prepared: neutral, code: "ja", sameLanguage: false))
        precondition(SpeechRevision.japaneseReviewIssue("先輩、今仕事中ですか？", input: sample) != nil)
        var school = sample; school.previousUtterance = "佢係大我一屆嘅學長。"
        precondition(SpeechRevision.japaneseReviewIssue("先輩、今仕事中ですか？", input: school) == nil)
        let date = "唔係今日，係聽日三點，號碼係AB-317。"
        precondition(!SpeechRevision.isSuitable("今日はありません。明日3時です。予約番号はAB-317です。", original: date, prepared: date, code: "ja", sameLanguage: false))
        precondition(!SpeechRevision.isSuitable("今日ではなく、明日の3時です。", original: date, prepared: date, code: "ja", sameLanguage: false))
        precondition(SpeechRevision.isSuitable("今日ではなく、明日の3時です。番号はAB-317です。", original: date, prepared: date, code: "ja", sameLanguage: false))
        precondition(SpeechRevision.unquotedMessage("「今、仕事中？」", source: neutral) == "今、仕事中？")
        precondition(SpeechRevision.unquotedMessage("「今、仕事中？」", source: "「返緊工？」") == "「今、仕事中？」")
        let ja = LanguageChoice(name: "日本語（日文）", code: "ja")
        let risky = "返信する際は丁寧な口調でください。"
        let source = "Use a polite tone when replying."
        guard let issue = SpeechRevision.screenIssue(risky, source: source, target: ja) else { fatalError("Missing predicate accepted") }
        let repaired = try await SpeechRevision.repairCaption(risky, source: source, from: Locale(identifier:"en"), target: ja, issue: issue)
        precondition(repaired == "返信する際は丁寧な口調でお願いします。")
        precondition(SpeechRevision.screenIssue("よく読んでください。", source: "Please read carefully.", target: ja) == nil)
        precondition(!SpeechRevision.fitsCaption("返信に必要な手順を説明します。\n1. あいさつ。\n2. お礼。", draft: risky))
        if !CommandLine.arguments.contains("--semantic") {
            let english = try await ScreenText.recognize(fixture("Where is the station?"))
            precondition(english.contains("Where is the station"))
            let japanese = try await ScreenText.recognize(fixture("明日は朝から雨が降ります。"))
            precondition(japanese.contains("明日") && japanese.contains("雨"), "Japanese OCR: " + japanese)
            do {
                _ = try await ScreenText.recognize(fixture(""))
                fatalError("Blank image produced text")
            } catch ScreenText.Failure.noText {}
            let translated = try await DraftTranslation.local(english, to: ja)
            precondition(translated.contains("駅"), "Expected the Japanese word for station")
            print("OCR + screen translation: " + english + " → " + translated)
            print("PASS Japanese/English/blank OCR, translation, context isolation and expiry")
            return
        }
        let cases = [
            ("context", "喺日本人嘅雨景入面，呢段話水蛇春咁長，幫我執好文法，寫到似平時傾偈。", "我想把口語譯成自然日文，講緊語境同文法。"),
            ("rain", "我想影窗外嘅雨景，記得帶把遮。", "我哋頭先講緊日文文法。"),
            ("working", "師兄，個功能而家用得喇。", "頭先個翻譯功能仲未整好。"),
            ("forced", "我今日畀老細逼住返工。", "我想放假。"),
            ("grammar", "昨日、駅に行きます。", "昨天發生嘅事。"),
            ("clarification", "私は降る雨のことではなく、文法の雨のことです。言語の語。", "会話に合う日本語の文脈について話しています。")
        ]
        let selected = CommandLine.arguments.first { $0.hasPrefix("--case=") }.map { String($0.dropFirst(7)) }
        for (tag, current, previous) in cases where selected == nil || selected == tag {
            let spoken = Locale(identifier: ["grammar", "clarification"].contains(tag) ? "ja-JP" : "zh-HK")
            let mode: RevisionMode = CommandLine.arguments.contains("--account") ? .localThenAccount : .local
            let result = try await SpeechRevision.render(current, target: ja, spoken: spoken,
                previous: previous, mode: mode, allowOrdinaryAccount: false)
            let answer = result.text
            let route = result.usedPlainFallback ? "ordinary translation fallback" : "contextual revision"
            print("\(tag) [\(route)] \(answer)")
            fflush(stdout)
            switch tag {
            case "context": precondition(!answer.contains("雨") && !answer.contains("蛇") && answer.contains("文法") && ["会話", "話し言葉", "普段", "日常", "自然"].contains(where: answer.contains) && ["長", "冗", "くど", "だらだら", "短く"].contains(where: answer.contains))
            case "rain": precondition(answer.contains("雨") && answer.contains("傘"))
            case "working": precondition(["使え", "使える", "動", "利用"].contains(where: answer.contains) && !answer.contains("させら") && !answer.contains("強制"))
            case "forced": precondition(!answer.contains("機能") && ["強", "無理", "させら", "やらされ", "かされ", "ざるを得"].contains(where: answer.contains))
            case "clarification": precondition(!answer.contains("文法の雨") && (answer.contains("語") || answer.contains("文脈")))
            case "grammar": precondition(!answer.contains("行きます") && (answer.contains("行きまし") || answer.contains("行った")))
            default: break
            }
        }
        if let selected { print("PASS " + selected) }
        else { print("PASS context, literal rain, working feature, coercion, grammar and clarification") }
    }
}
