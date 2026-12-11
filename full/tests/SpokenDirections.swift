import Foundation

@main
struct SpokenDirections {
    static func main() async throws {
        let hk = Locale(identifier: "zh-HK")
        func prepare(_ source: String, _ context: String? = nil) -> String {
            SpeechRevision.preparedText(TranslationInput(text: source, target: "English",
                previousUtterance: context), spoken: hk)
        }
        let station = "請問最近的地鐵站在哪裡?"
        precondition(prepare(station) == "請問距離最近的地鐵站在哪裡?")
        precondition(prepare("最近嘅藥房喺邊度？") == "距離最近嘅藥房喺邊度？")
        precondition(prepare("最近嘅出口點行？","上一句講緊文法。") == "距離最近嘅出口點行？")
        precondition(prepare("最近的车站怎么走？").contains("距離最近"))
        for temporal in ["最近有冇去過地鐵站？", "最近的新聞在哪裡睇？", "最近的地鐵站事故，邊度有報道？",
                         "最近的酒店優惠在哪裡？", "離我最近嘅藥房喺邊度？", "我最近去過便利店。"] {
            precondition(prepare(temporal) == temporal, temporal)
        }
        precondition(prepare(prepare(station)) == prepare(station))
        func valid(_ english: String, source: String = "請問最近的地鐵站在哪裡?") -> Bool {
            SpeechRevision.isSuitable(english, original: source, prepared: prepare(source), code: "en", sameLanguage: false)
        }
        precondition(!valid("Excuse me, where is the subway station recently?"))
        precondition(!valid("Where is the subway station?"))
        precondition(valid("Where is the nearest subway station?"))
        precondition(valid("Where is the closest metro station?"))
        precondition(valid("Have you been there recently?", source: "最近有冇去過嗰度？"))
        print("PASS distance, time, contextual ambiguity and translation validation")
        if CommandLine.arguments.contains("--local") {
            for (source, expected) in [(station, ["nearest","closest"]), ("你最近有冇去過日本？", ["recently","lately"])] {
                let output = try await SpeechRevision.render(source, target: .init(name:"English",code:"en"),
                    spoken: hk, previous:nil, mode:.local, allowOrdinaryAccount:false)
                print(source, output.text)
                guard expected.contains(where: output.text.lowercased().contains) else { exit(1) }
            }
        }
    }
}
