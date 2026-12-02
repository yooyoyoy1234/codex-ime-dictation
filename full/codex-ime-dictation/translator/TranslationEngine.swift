import Foundation
import NaturalLanguage
#if canImport(Translation) && compiler(>=6.2)
import Translation
#endif

struct LanguageChoice: Sendable {
    let name: String
    let code: String?
}

enum DraftTranslation {
    private struct LocalError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func local(_ text: String, to target: LanguageChoice, spokenLocale: Locale? = nil,
                      screenSource: Locale? = nil) async throws -> String {
        switch try route(text, to: target, spokenLocale: spokenLocale, screenSource: screenSource) {
        case .ready(let value): return value
        case .pair(let from, let to):
            #if canImport(Translation) && compiler(>=6.2)
            if #available(macOS 26.0, *) {
                let value = try await Installed.shared.single(text, from: from, to: to, speech: spokenLocale != nil)
                if screenSource != nil, let issue = SpeechRevision.screenIssue(value, source: text, target: target) {
                    return try await SpeechRevision.repairCaption(value, source: text, from: Locale(identifier: from.maximalIdentifier), target: target, issue: issue)
                }
                return value
            }
            #endif
            throw LocalError("呢個版本嘅本機翻譯需要 macOS 26 或以上。")
        }
    }

    private enum Route { case ready(String), pair(Locale.Language, Locale.Language) }

    private static func route(_ text: String, to target: LanguageChoice, spokenLocale: Locale?,
                              screenSource: Locale?) throws -> Route {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LocalError("未有文字可以翻譯。")
        }
        guard let code = target.code,
              code.range(of: #"^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8})*$"#, options: .regularExpression) != nil else {
            throw LocalError("本機未能識別目標語言「\(target.name)」。")
        }
        if screenSource != nil, code == "ja" {
            let ui = ["復原":"元に戻す", "還原":"元に戻す", "取消":"キャンセル", "儲存":"保存",
                      "提交":"送信", "檢視變更":"変更を確認", "undo":"元に戻す", "redo":"やり直す",
                      "save":"保存", "cancel":"キャンセル"]
            if let localized = ui[screenLabel(text).lowercased()] { return .ready(localized) }
        }
        let hint = speechLanguage(spokenLocale, compatibleWith: text)
        let source = try screenSource?.language ?? identify(text, hint: hint)
        var destination = Locale.Language(identifier: code)
        if destination.languageCode?.identifier == "yue" && destination.maximalIdentifier == "yue-Hant-HK" {
            // Apple's Cantonese text model identifies itself as zh-HK.
            destination = Locale.Language(identifier: "zh-HK")
        }
        if source.languageCode?.identifier == "zh", destination.languageCode?.identifier == "zh" {
            // A Chinese script guess alone cannot establish Mandarin/Cantonese equivalence.
            if source.minimalIdentifier == destination.minimalIdentifier,
               source.minimalIdentifier == "zh-HK" || hint?.minimalIdentifier == source.minimalIdentifier { return .ready(text) }
            throw LocalError("本機未能可靠分辨呢次中文語體或繁簡轉換。")
        }
        if source.minimalIdentifier == destination.minimalIdentifier { return .ready(text) }
        if destination.region == nil, source.languageCode == destination.languageCode, source.script == destination.script { return .ready(text) }
        return .pair(source, destination)
    }

    /// Resolves each visible paragraph separately, then streams each language pair as a native batch.
    @MainActor static func screenBatch(_ input: [(text: String, source: Locale?)], to target: LanguageChoice,
                                       received: @escaping @MainActor (String, String) -> Void) async {
        var groups: [(from: Locale.Language, to: Locale.Language, texts: [String])] = []
        for item in input {
            if Task.isCancelled { return }
            // A booking reference or a standalone bullet has no language to detect.
            if !item.text.unicodeScalars.contains(where: CharacterSet.letters.contains) ||
                item.text.range(of: #"^[A-Za-z]{1,8}-[0-9]{2,}$"#, options: .regularExpression) != nil {
                received(item.text, item.text)
                continue
            }
            switch try? route(item.text, to: target, spokenLocale: nil, screenSource: item.source) {
            case .ready(let value): received(item.text, value)
            case .pair(let from, let to):
                if let index = groups.firstIndex(where: { $0.from == from && $0.to == to }) {
                    groups[index].texts.append(item.text)
                } else { groups.append((from, to, [item.text])) }
            case nil: continue
            }
        }
        #if canImport(Translation) && compiler(>=6.2)
        if #available(macOS 26.0, *) {
            var review: [(source: String, draft: String, from: Locale, issue: String)] = []
            for group in groups {
                if Task.isCancelled { return }
                try? await Installed.shared.batch(group.texts, from: group.from, to: group.to) { source, draft in
                    if let issue = SpeechRevision.screenIssue(draft, source: source, target: target) {
                        review.append((source, draft, Locale(identifier: group.from.maximalIdentifier), issue))
                    } else { received(source, draft) }
                }
            }
            // Show ready rows immediately. Only a suspect paragraph waits for the local editor.
            for item in review {
                if Task.isCancelled { return }
                if let value = try? await SpeechRevision.repairCaption(item.draft, source: item.source, from: item.from,
                                                                        target: target, issue: item.issue) {
                    received(item.source, value)
                }
            }
        }
        #endif
    }

    static func screenSource(_ text: String) -> Locale? {
        // Quoted examples, file names and shortcuts do not determine the language of the surrounding prose.
        let prose = text.replacingOccurrences(of: #"[「『“][^」』”]*[」』”]|`[^`]*`"#, with: " ", options: .regularExpression)
        if prose.range(of: #"[嘅哋喺佢咗啲冇嚟噉嗰嘢喎]|我用.{0,16}驗證|換句|譯文亦"#, options: .regularExpression) != nil {
            return Locale(identifier: "zh-HK")
        }
        if prose != text, let language = try? identify(prose, hint: nil) { return Locale(identifier: language.minimalIdentifier) }
        let label = screenLabel(text)
        // Short kanji-only field labels often have too little context for the
        // language classifier. 駅 and several other Japanese forms identify them.
        if label.count <= 16, label.range(of: #"^[\p{Han}\p{Hiragana}\p{Katakana}]+$"#, options: .regularExpression) != nil,
           label.range(of: #"[駅働込畑峠栃辻発図転続]"#, options: .regularExpression) != nil {
            return Locale(identifier: "ja")
        }
        if ["復原", "還原", "儲存", "取消", "確定", "密碼", "名稱", "電郵", "提交", "上一步", "下一步", "設定"].contains(label) {
            return Locale(identifier: "zh-Hant")
        }
        if ["undo","redo","ok","yes","no","go","id","zip","to","cc","save","name","email","next","back","edit","add","send","on","off","form","submit"].contains(label.lowercased()) {
            return Locale(identifier: "en")
        }
        if let source = try? identify(text, hint: nil) { return Locale(identifier: source.minimalIdentifier) }
        if text.range(of: #"[\p{Hiragana}\p{Katakana}]"#, options: .regularExpression) != nil { return Locale(identifier: "ja") }
        if text.range(of: #"\p{Hangul}"#, options: .regularExpression) != nil { return Locale(identifier: "ko") }
        return nil
    }

    private static func screenLabel(_ text: String) -> String {
        // Vision can read the curved Undo arrow beside a short button as a Japanese comma.
        text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(
            of: #"[\s、↶↺]+$"#, with: "", options: .regularExpression)
    }

    private static func speechLanguage(_ locale: Locale?, compatibleWith text: String) -> Locale.Language? {
        guard let language = locale?.language, let script = language.script?.identifier else { return nil }
        // The selected recognizer is informative for short utterances. Avoid applying that
        // hint to an utterance written in a different script, e.g. "OK" in Cantonese mode.
        let pattern: String
        switch script {
        case "Hant", "Hans":
            guard text.range(of: #"[\p{Hiragana}\p{Katakana}\p{Hangul}]"#, options: .regularExpression) == nil else { return nil }
            pattern = #"\p{Han}"#
        case "Jpan": pattern = #"[\p{Han}\p{Hiragana}\p{Katakana}]"#
        case "Kore": pattern = #"[\p{Hangul}\p{Han}]"#
        default: pattern = "\\p{\(script)}"
        }
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        if language.languageCode?.identifier == "yue" { return Locale.Language(identifier: "zh-HK") }
        return language
    }

    private static func identify(_ text: String, hint: Locale.Language?) throws -> Locale.Language {
        func fallback() throws -> Locale.Language {
            guard let hint else { throw LocalError("本機未能可靠判斷原文語言。") }
            return hint
        }
        guard text.unicodeScalars.filter(CharacterSet.letters.contains).count >= 4 else { return try fallback() }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let guesses = recognizer.languageHypotheses(withMaximum: 3).sorted { $0.value > $1.value }
        guard let first = guesses.first, first.key != .undetermined else { return try fallback() }
        let chinese = first.key == .traditionalChinese || first.key == .simplifiedChinese
        if chinese {
            // NaturalLanguage reports script, not dialect. The explicitly selected Hong Kong
            // recognizer or distinctive colloquial words can identify the Cantonese model.
            if let hint, hint.minimalIdentifier == "zh-HK" { return hint }
            let phrases = ["唔該", "唔该", "唔使", "唔好", "唔係", "可唔可以", "我哋", "你哋",
                           "佢哋", "喺度", "喺邊", "嗰個", "嗰啲", "呢啲", "乜嘢", "做咩"]
            let markers = Set("嘅哋喺佢咗啲冇嚟噉嗰嘢喎")
            if first.value >= 0.5 && (phrases.contains(where: text.contains) || markers.intersection(text).count >= 2) {
                return Locale.Language(identifier: "zh-HK")
            }
        }
        let second = guesses.dropFirst().first?.value ?? 0
        guard first.value >= 0.72, first.value - second >= 0.25 else { return try fallback() }
        return Locale.Language(identifier: first.key.rawValue)
    }

    #if canImport(Translation) && compiler(>=6.2)
    @available(macOS 26.0, *)
    private actor Installed {
        static let shared = Installed()
        private let availability = LanguageAvailability()
        private var sessions: [(key: String, session: TranslationSession)] = []

        private func session(from: Locale.Language, to: Locale.Language, lane: String) async throws -> TranslationSession {
            let key = lane + "/" + from.minimalIdentifier + "/" + to.minimalIdentifier
            if let index = sessions.firstIndex(where: { $0.key == key }) {
                let hit = sessions.remove(at: index); sessions.append(hit); return hit.session
            }
            var preferred: TranslationSession?
            #if compiler(>=6.3)
            if #available(macOS 26.4, *), lane == "screen" || lane == "speech" {
                let strategy: TranslationSession.Strategy = lane == "speech" ? .highFidelity : .lowLatency
                if await LanguageAvailability(preferredStrategy: strategy).status(from: from, to: to) == .installed {
                    preferred = TranslationSession(installedSource: from, target: to, preferredStrategy: strategy)
                }
            }
            #endif
            let value: TranslationSession
            if let preferred { value = preferred }
            else {
                let languages = await availability.supportedLanguages
                guard let source = languages.first(where: { $0.minimalIdentifier == from.minimalIdentifier }),
                      let target = languages.first(where: { $0.minimalIdentifier == to.minimalIdentifier }),
                      await availability.status(from: source, to: target) == .installed else {
                    throw LocalError("本機未有可用嘅「\(from.minimalIdentifier) → \(to.minimalIdentifier)」語言組合。")
                }
                value = TranslationSession(installedSource: source, target: target)
            }
            try Task.checkCancellation()
            sessions.removeAll { $0.key == key }
            if sessions.count >= 4 { sessions.removeFirst() }
            sessions.append((key, value))
            return value
        }

        func single(_ text: String, from: Locale.Language, to: Locale.Language, speech: Bool) async throws -> String {
            let engine = try await session(from: from, to: to, lane: speech ? "speech" : "text")
            do {
                try Task.checkCancellation()
                let value = try await engine.translate(text).targetText
                try Task.checkCancellation()
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LocalError("本機翻譯未有回傳文字。") }
                return value
            } catch { sessions.removeAll { $0.session === engine }; throw error }
        }

        func batch(_ texts: [String], from: Locale.Language, to: Locale.Language,
                   received: @escaping @MainActor (String, String) -> Void) async throws {
            let engine = try await session(from: from, to: to, lane: "screen")
            let requests = texts.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
            var completed = Set<Int>()
            do {
                for try await item in engine.translate(batch: requests) {
                    try Task.checkCancellation()
                    guard let id = item.clientIdentifier.flatMap(Int.init), texts.indices.contains(id),
                          !item.targetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    completed.insert(id)
                    await received(texts[id], item.targetText)
                }
            } catch { sessions.removeAll { $0.session === engine }; try Task.checkCancellation() }
            // Some system models reject an individual member of a batch. Recover the remaining paragraphs separately.
            for i in texts.indices where !completed.contains(i) {
                try Task.checkCancellation()
                if let value = try? await single(texts[i], from: from, to: to, speech: false) { await received(texts[i], value) }
            }
        }
    }
    #endif
}
