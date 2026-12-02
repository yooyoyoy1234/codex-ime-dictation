import Foundation

// Build with the translator Swift sources except RelayApp.swift.
@main enum NativeComposerHoldTest {
    static func main() {
        let hold = #"{"command":"globalDictationHold","key":"RightOption"}"#
        let touch = #"{"command":"composer.toggleDictation","key":"Dictation"}"#
        let otherTap = #"{"command":"globalDictationSingleTap","key":"Ctrl+Shift+Space"}"#
        let voiceOff = #"{"command":"realtimeVoice","key":null}"#
        func selected(_ bindings: [String]) -> Bool {
            CodexComposerHold.selected(in: Data(("[" + bindings.joined(separator: ",") + "]").utf8))
        }
        precondition(selected([hold, touch, otherTap, voiceOff]))
        precondition(selected([hold.replacingOccurrences(of: "RightOption", with: "RightAlt")]))
        for command in ["composer.toggleDictation", "realtimeVoice", "globalDictationSingleTap", "openAvatarOverlay"] {
            precondition(!selected([hold, #"{"command":"\#(command)","key":"RightOption"}"#]))
        }
        precondition(!selected([hold, hold]))
        precondition(!selected([touch, otherTap, voiceOff]))
        precondition(!selected([hold.replacingOccurrences(of: "RightOption", with: "LeftOption")]))
        precondition(!CodexComposerHold.selected(in: Data("invalid".utf8)))

        var timing = NativeDictationTiming(now: 0)
        precondition(timing.update(now: 0.3, microphone: true, pasteboardCount: 4) == .none)
        precondition(timing.phase == .recording)
        timing.likelyStop()
        precondition(timing.update(now: 2, microphone: false, pasteboardCount: 4) == .borrow)
        precondition(timing.update(now: 3.4, microphone: false, pasteboardCount: 5) == .none)
        precondition(timing.update(now: 4.2, microphone: false, pasteboardCount: 6) == .none)
        precondition(timing.update(now: 5.6, microphone: false, pasteboardCount: 6) == .finish)
        var noAudio = NativeDictationTiming(now: 0)
        precondition(noAudio.update(now: 2.6, microphone: false, pasteboardCount: 0) == .finish)
        let lease = NativeInputLease(original: "Quick", borrowed: "ABC")
        precondition(lease.restore(sameWindow: true, currentSource: "ABC") == .here)
        precondition(lease.restore(sameWindow: true, currentSource: "Pinyin") == .relinquish)
        precondition(lease.restore(sameWindow: false, currentSource: "ABC") == .waitForWindow)
        print("Verified exclusive hold selection, conflicting voice shortcuts, paste timing and source restoration")
    }
}
