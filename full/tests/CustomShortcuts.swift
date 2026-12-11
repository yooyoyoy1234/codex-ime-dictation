import Foundation
import CoreGraphics

// Link with RightHandShortcut.swift and SystemHotKeys.swift. Does not post events or use the microphone.
@main enum CustomShortcutTests {
    @MainActor static func main() {
        let suite = "test.relay.shortcuts." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        precondition(RelayBindings.load(prefs) == RelayBindings())
        let bindings = RelayBindings(original: 0x08, speech: 0x01 | 0x04, screen: 0x20 | 0x10, external: 0)
        precondition(bindings.save(prefs))
        precondition(RelayBindings.load(prefs) == bindings)
        for mask: UInt64 in [0x40, 0x02, 0x04, 0x01, 0x10, 0x05, 0x30, 0x1234, 0x200000] {
            var bad = bindings
            bad.original = mask
            precondition(!bad.save(prefs))
            precondition(RelayBindings.load(prefs) == bindings)
        }
        prefs.set(Data("invalid".utf8), forKey: RelayBindings.preference)
        precondition(RelayBindings.load(prefs) == RelayBindings())
        var calls: [String] = []
        let keys = RightHandShortcut(onDown: { calls.append("speech") }, onUp: { calls.append("up") },
                                     onCancel: { calls.append("cancel") }, onScreen: { calls.append("screen") })
        keys.onExtraOriginal = { calls.append("original"); return true }
        func flags(_ value: UInt64) { keys.handleGestureEvent(.flagsChanged, flags: value) }
        func wait(_ seconds: TimeInterval = 0.06) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func expect(_ events: [String]) { wait(); precondition(events == calls, "unexpected callbacks: \(calls)"); calls = [] }
        keys.configure(bindings)
        flags(0x01); flags(0x05); flags(0x04); flags(0)
        expect(["speech", "up"])
        flags(0x10); flags(0x30); flags(0x30); flags(0x20); flags(0)
        expect(["screen"])
        for old: UInt64 in [0x21, 0x2040, 0x50] { flags(old); flags(0) }
        expect([])
        flags(0x08); wait(0.36); flags(0); expect(["original", "up"])
        flags(0x08); keys.handleGestureEvent(.keyDown, flags: 0); wait(0.36); flags(0); expect([])
        flags(0x08); wait(0.36); keys.handleGestureEvent(.keyDown, flags: 0); flags(0); expect(["original","cancel"])
        flags(0x08); wait(0.36); keys.configure(RelayBindings()); flags(0); expect(["original","cancel"])
        flags(0x21); flags(0); expect(["screen"])
        keys.configure(RelayBindings(original: 0x0a, speech: 0, screen: 0, external: 0))
        flags(0x08); flags(0x0a); wait(0.36); flags(2); flags(0); expect(["original","up"])
        flags(0x21); flags(0); flags(0x50); flags(0); expect([])
        for a in RelayBindings.modifiers {
            for b in RelayBindings.modifiers where a.bit != b.bit {
                let mask = a.bit | b.bit
                var state = RightHandShortcutState(mask: mask)
                precondition(state.modifiers(a.bit) == nil)
                precondition(state.modifiers(mask) == .down)
                precondition(state.modifiers(b.bit) == .up)
                precondition(state.modifiers(0) == nil)
            }
        }
        print("PASS custom shortcuts, 56 ordered pairs, conflicts, persistence, disabled shortcuts, reset, cancellation and typing")
    }
}
