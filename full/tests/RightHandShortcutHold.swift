import Foundation
import CoreGraphics

// Compile with RightHandShortcut.swift and SystemHotKeys.swift. Events go directly to the
// listener's normal handler. No events are posted to the OS and no mic is opened.
@main enum RightHandShortcutHoldTest {
    @MainActor static func main() {
        let cmd = RightHandShortcutState.rightCommand
        let option = RightHandShortcutState.rightOption
        var calls: [String] = []
        let shortcut = RightHandShortcut(onDown: { calls.append("down") },
                                         onUp: { calls.append("up") },
                                         onCancel: { calls.append("cancel") }, onScreen: { calls.append("screen") })
        func wait(_ seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        func flags(_ value: UInt64) { shortcut.handleGestureEvent(.flagsChanged, flags: value) }

        // These delivered flags represent a held keyboard chord even when the
        // global per-key bitmap has no corresponding entries. The real timer runs.
        for (first, remaining, heldFor) in [(cmd, option, 4.0), (option, cmd, 1.8)] {
            calls.removeAll()
            flags(first)
            flags(cmd | option)
            wait(heldFor)
            precondition(calls == ["down"], "Held chord was cancelled before release")
            flags(remaining)
            flags(remaining)
            flags(0)
            wait(0.12)
            precondition(calls == ["down", "up"], "Expected exactly one completion")
        }

        calls.removeAll()
        flags(option)
        flags(0)
        wait(0.1)
        precondition(calls.isEmpty, "Solo Option must remain available for original dictation")

        flags(cmd | option)
        wait(0.1)
        shortcut.handleGestureEvent(.keyDown, flags: cmd | option)
        flags(0)
        wait(0.1)
        precondition(calls == ["down", "cancel"], "A different key must cancel the shortcut")

        calls.removeAll()
        flags(cmd | option)
        wait(0.1)
        shortcut.stop()
        flags(0)
        wait(0.1)
        precondition(calls == ["down", "cancel"], "Stopping the listener must cancel held audio")
        let left = RightHandShortcutState.leftControl
        let alt = RightHandShortcutState.leftOption
        for first in [left, alt] {
            for remaining in [left, alt] {
                calls.removeAll()
                flags(first); flags(left | alt); flags(left | alt); flags(remaining); flags(0)
                wait(0.08)
                precondition(calls == ["screen"])
            }
        }
        calls.removeAll()
        flags(left | alt); shortcut.handleGestureEvent(.keyDown, flags: 0); flags(0)
        flags(left | alt | cmd); flags(0)
        wait(0.08)
        precondition(calls.isEmpty)
        let control = RightHandShortcutState.rightControl
        for (first, remaining) in [(control,option),(option,control)] {
            calls.removeAll()
            flags(first); flags(control | option); flags(control | option); flags(remaining); flags(0)
            wait(0.08)
            precondition(calls == ["screen"], "Bare right Control + right Option should toggle once")
        }
        calls.removeAll()
        flags(control | option); shortcut.handleGestureEvent(.keyDown,flags:0); flags(control); flags(0)
        flags(0x01 | option | CGEventFlags.maskControl.rawValue); flags(0)
        flags(control | 0x20 | CGEventFlags.maskAlternate.rawValue); flags(0)
        flags(control | option | cmd); flags(option); flags(0)
        wait(0.08); precondition(calls.isEmpty, "Left-hand keys, typing and mixed chords must be ignored")
        print("Passed screen shortcut, both release orders and normal typing")
        print("Passed sustained holds, both release orders, solo Option and interruption")
    }
}
