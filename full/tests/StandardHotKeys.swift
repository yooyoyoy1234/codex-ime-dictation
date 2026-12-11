// Compile with RightHandShortcut.swift and SystemHotKeys.swift. No mic, keyboard
// injection, editing of preferences or connection to Codex is involved.
import AppKit
import Carbon

@main enum StandardHotKeysTest {
    @MainActor static func main() {
        let old = #"{"original":0,"speech":80,"screen":33,"external":8256}"#
        let decoded = try! JSONDecoder().decode(RelayBindings.self, from: Data(old.utf8))
        precondition(decoded == RelayBindings())
        precondition(SystemChord.choices.count == 48)
        precondition(Set(SystemChord.choices.map { $0.0 }).count == 48)
        for (code, name) in SystemChord.choices {
            let chord = SystemChord(key: code, flags: 0)
            precondition(chord.valid == (name.count > 1))
            precondition(SystemChord(key: code, flags: 0x01).valid)
        }
        let chord = RelayBindings(original: 1, speech: 9, screen: 0, external: 0, mainKeys: [0:0, 1:7, 2:103])
        precondition(chord.issue == nil)
        precondition(try! JSONDecoder().decode(RelayBindings.self, from: JSONEncoder().encode(chord)) == chord)
        precondition(RelayBindings(original: 8, mainKeys: [0:9]).issue == .reserved)
        precondition(RelayBindings(original: 0, mainKeys: [0:0]).issue == .unsafeKey)
        precondition(RelayBindings(original: 0x02, mainKeys: [0:0]).issue == .unsafeKey)
        precondition(RelayBindings(original: 0x01, mainKeys: [0:255]).issue == .unsafeKey)
        precondition(RelayBindings(original: 0x01, mainKeys: [4:2]).issue == .invalid)
        precondition(RelayBindings(original: 1, speech: 0x2000, mainKeys: [0:0, 1:0]).issue == .conflict)
        precondition(RelayBindings(original: 1, speech: 9, mainKeys: [1:12]).issue == .conflict)
        var events: [String] = []
        let keys = RightHandShortcut(onDown: { events.append("speech") }, onUp: { events.append("up") },
            onCancel: { events.append("cancel") }, onScreen: { events.append("screen") })
        keys.onExtraOriginal = { events.append("original"); return true }
        keys.configure(chord)
        func expect(_ wanted: [String]) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.04))
            precondition(events == wanted, "unexpected callbacks: \(events)")
            events = []
        }
        keys.handleGestureEvent(.flagsChanged, flags: 1)
        keys.handleGestureEvent(.flagsChanged, flags: 9)
        keys.handleGestureEvent(.keyDown, flags: 0)
        keys.handleSystemKey(1, down: true)
        keys.handleSystemKey(1, down: true)
        keys.handleGestureEvent(.flagsChanged, flags: 1)
        keys.handleSystemKey(1, down: false)
        keys.handleGestureEvent(.flagsChanged, flags: 0)
        expect(["speech","up"])
        keys.handleSystemKey(2, down: true); keys.handleSystemKey(2, down: false)
        keys.handleSystemKey(2, down: false); expect(["screen"])
        keys.handleSystemKey(0, down: true); keys.handleSystemKey(0, down: false)
        expect(["original","up"])
        keys.handleSystemKey(1, down: true); keys.stop(); expect(["speech","cancel"])
        print("PASS Beta 14 migration, 48 keys, text safety, conflicts, hold, release and interruption")
    }
}
