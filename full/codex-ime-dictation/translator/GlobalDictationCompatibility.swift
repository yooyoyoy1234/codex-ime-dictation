import AppKit
import Carbon
import CoreAudio

// The caller supplies the recording signal for the active gesture.
struct NativeDictationTiming {
    enum Phase { case armed, recording, ending, waitingForPaste, finished }
    enum Action: Equatable { case none, borrow, finish }
    private(set) var phase: Phase = .armed
    let began: TimeInterval
    private var borrowedAt: TimeInterval?
    private var lastChange: TimeInterval?
    private var clipboardCount: Int?
    private var endingHint = false

    init(now: TimeInterval) { began = now }

    mutating func likelyStop() { if phase == .recording { endingHint = true } }

    mutating func update(now: TimeInterval, microphone: Bool?, pasteboardCount: Int) -> Action {
        guard let microphone, phase != .finished, now - began < 360 else { phase = .finished; return .finish }
        switch phase {
        case .armed:
            guard now - began <= 2.5 else { phase = .finished; return .finish }
            if microphone { phase = .recording }
        case .recording:
            if endingHint || !microphone {
                phase = microphone ? .ending : .waitingForPaste
                borrowedAt = now
                clipboardCount = pasteboardCount
                return .borrow
            }
        case .ending, .waitingForPaste:
            guard let borrowedAt, now - borrowedAt < 15 else { phase = .finished; return .finish }
            if phase == .waitingForPaste && microphone { phase = .finished; return .finish }
            if !microphone { phase = .waitingForPaste }
            if clipboardCount != pasteboardCount {
                clipboardCount = pasteboardCount
                lastChange = now
            }
            if phase == .waitingForPaste, let lastChange, now - lastChange >= 1.25 {
                phase = .finished
                return .finish
            }
        case .finished: return .finish
        }
        return .none
    }
}

struct NativeInputLease {
    enum Restore: Equatable { case here, waitForWindow, relinquish }
    var original: String
    var borrowed: String

    func restore(sameWindow: Bool, currentSource: String?) -> Restore {
        guard sameWindow else { return .waitForWindow }
        guard currentSource == borrowed else { return .relinquish }
        return .here
    }
}

@MainActor
final class GlobalDictationCompatibility: NSObject {
    private struct Target {
        let app: NSRunningApplication
        let root: AXUIElement
        let window: AXUIElement?
        let weChatWindow: CGWindowID?
        let field: AXUIElement?
        let source: TISInputSource
        let sourceID: String
        let abc: TISInputSource
        let abcID: String
    }
    private var monitor: Any?
    private var focusMonitor: Any?
    private var weChatKeyTimer: Timer?
    private var timer: Timer?
    private var target: Target?
    private var pendingRestore: (Target, NativeInputLease)?
    private var clock: NativeDictationTiming?
    private var leased = false
    private var rightDown = false
    private var pressTime: TimeInterval = 0
    private var codexPath: String?
    private(set) var isEnabled = false

    @discardableResult
    func enable() -> Bool {
        if isEnabled { return true }
        // Older HALs report whether a microphone is busy, but not which process
        // owns the input. Such a signal must never trigger an IME change.
        guard #available(macOS 14.2, *), AXIsProcessTrusted(),
              CGPreflightListenEventAccess() || CGRequestListenEventAccess() else { return false }
        codexPath = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")?
            .resolvingSymlinksInPath().appendingPathComponent("Contents").path
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            // 0x3d is the hardware Right Option and 0x40 its device-dependent right-side flag.
            guard event.keyCode == 0x3d, let cg = event.cgEvent,
                  cg.getIntegerValueField(.eventSourceStateID) != CGEventSourceStateID.privateState.rawValue else { return }
            let flags = cg.flags
            let down = flags.rawValue & 0x40 != 0
            let mixed = !flags.intersection([.maskCommand, .maskControl, .maskShift, .maskSecondaryFn]).isEmpty
                         || flags.rawValue & 0x20 != 0
            let time = event.timestamp
            Task { @MainActor [weak self] in self?.rightEdge(down: down, mixed: mixed, time: time) }
        }
        isEnabled = monitor != nil
        if isEnabled {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(frontChanged),
                name: NSWorkspace.didActivateApplicationNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(willQuit),
                name: NSApplication.willTerminateNotification, object: nil)
            configureWeChatKeys()
        }
        return isEnabled
    }

    // A combined translation gesture belongs to the other microphone path.
    // Drop a pending solo-Option gesture without altering the user's key events.
    func translationGestureBegan() { finish() }

    func disable() {
        isEnabled = false
        weChatKeyTimer?.invalidate(); weChatKeyTimer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        finish()
        rightDown = false
        tryRestore()
        // A different document's source must never be overwritten. If the
        // helper remains open, finish cleanup when the original document returns.
        schedule()
    }

    @objc private func willQuit() { disable() }
    private func configureWeChatKeys() {
        let active = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.tencent.xinWeChat"
        guard active else { weChatKeyTimer?.invalidate(); weChatKeyTimer = nil; return }
        guard weChatKeyTimer == nil else { return }
        rightDown = CGEventSource.flagsState(.combinedSessionState).rawValue & 0x40 != 0
        let timer = Timer(timeInterval: 0.045, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.tencent.xinWeChat" else { return }
                let flags = CGEventSource.flagsState(.combinedSessionState)
                let mixed = !flags.intersection([.maskCommand,.maskControl,.maskShift,.maskSecondaryFn]).isEmpty || flags.rawValue & 0x20 != 0
                let down = flags.rawValue & 0x40 != 0
                if mixed && self.target?.weChatWindow != nil { self.finish() }
                self.rightEdge(down: down, mixed: mixed, time: ProcessInfo.processInfo.systemUptime)
            }
        }
        weChatKeyTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func frontChanged() {
        configureWeChatKeys()
        if let t = target, !sameWindow(t) { finish() }
        tryRestore()
        schedule()
    }

    private func rightEdge(down: Bool, mixed: Bool, time: TimeInterval) {
        guard isEnabled, down != rightDown else { return }
        rightDown = down
        if mixed { if clock?.phase == .armed { finish() }; return }
        if down {
            pressTime = time
            if clock != nil {
                clock?.likelyStop()
                tick()
                return
            }
            tryRestore()
            guard pendingRestore == nil, let t = capture(), t.weChatWindow != nil || codexInput() == false else { return }
            target = t
            if t.weChatWindow != nil {
                focusMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                    if event.type == .keyDown, event.keyCode == 9, event.modifierFlags.contains(.command) { return }
                    Task { @MainActor in self?.finish() }
                }
            }
            clock = NativeDictationTiming(now: ProcessInfo.processInfo.systemUptime)
            schedule()
        } else if target?.weChatWindow != nil || time - pressTime >= 0.42 {
            clock?.likelyStop()
            tick()
        }
    }

    private func tick() {
        if pendingRestore != nil { tryRestore() }
        guard isEnabled, let t = target, var timing = clock else { schedule(); return }
        guard sameWindow(t), (!leased || safeFocus(t)), let current = Self.currentSourceID(),
              current == (leased ? t.abcID : t.sourceID) else { finish(); return }
        let now = ProcessInfo.processInfo.systemUptime
        // CoreAudio can keep reporting active input after Codex dictation stops.
        // In WeChat require a real solo hold, then use its release as the end.
        var recording = codexInput()
        if t.weChatWindow != nil {
            if !rightDown && timing.phase == .armed { finish(); return }
            if !rightDown || now - pressTime < 0.18 { recording = false }
        }
        let action = timing.update(now: now, microphone: recording,
                                   pasteboardCount: (leased || timing.phase == .recording) ? NSPasteboard.general.changeCount : 0)
        clock = timing
        // WeChat can omit its editable accessibility element. Let the input
        // method settle while the confirmed native recording is still active.
        if t.weChatWindow != nil, !leased, timing.phase == .recording, safeFocus(t),
           TISSelectInputSource(t.abc) == noErr { leased = true }
        switch action {
        case .none: return
        case .finish: finish()
        case .borrow:
            if leased { return }
            guard sameWindow(t), safeFocus(t), Self.currentSourceID() == t.sourceID else { finish(); return }
            if TISSelectInputSource(t.abc) == noErr {
                leased = true
            } else { finish() }
        }
    }

    private func finish() {
        if leased, let t = target {
            pendingRestore = (t, NativeInputLease(original: t.sourceID, borrowed: t.abcID))
        }
        if let focusMonitor { NSEvent.removeMonitor(focusMonitor); self.focusMonitor = nil }
        target = nil; clock = nil; leased = false
        tryRestore()
        schedule()
    }

    private func tryRestore() {
        guard let (t, lease) = pendingRestore else { return }
        if t.app.isTerminated { pendingRestore = nil; return }
        if let window = t.window, NSWorkspace.shared.frontmostApplication?.processIdentifier == t.app.processIdentifier {
            var role: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role) == .invalidUIElement {
                pendingRestore = nil
                return
            }
        }
        switch lease.restore(sameWindow: sameWindow(t), currentSource: Self.currentSourceID()) {
        case .waitForWindow: return
        case .relinquish: pendingRestore = nil
        case .here:
            if TISSelectInputSource(t.source) == noErr { pendingRestore = nil }
        }
    }

    private func schedule() {
        let interval: TimeInterval? = target != nil && isEnabled ? 0.12 : pendingRestore != nil ? 0.65 : nil
        guard let interval else { timer?.invalidate(); timer = nil; return }
        if timer?.timeInterval == interval { return }
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func sameWindow(_ t: Target) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == t.app.processIdentifier else { return false }
        if let id = t.weChatWindow { return DraftDestination.frontWindowID(t.app.processIdentifier) == id }
        guard let window = t.window, let current = Self.axElement(t.root, kAXFocusedWindowAttribute) else { return false }
        return CFEqual(current, window)
    }

    private func safeFocus(_ t: Target) -> Bool {
        guard !IsSecureEventInputEnabled() else { return false }
        let current = Self.axElement(t.root, kAXFocusedUIElementAttribute)
        guard let field = current, let original = t.field else { return current == nil && t.field == nil && t.weChatWindow != nil }
        guard CFEqual(field, original) else { return false }
        if t.weChatWindow != nil { return Self.weChatField(field) }
        return Self.ordinaryField(field) && !Self.hasMarkedText(field)
    }

    private static func hasMarkedText(_ field: AXUIElement) -> Bool {
        guard let v = axRead(field, "AXMarkedTextRange"), CFGetTypeID(v) == AXValueGetTypeID() else { return false }
        let ax = v as! AXValue
        var range = CFRange()
        return AXValueGetType(ax) == .cfRange && AXValueGetValue(ax, .cfRange, &range) && range.location >= 0 && range.length > 0
    }

    private func capture() -> Target? {
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier, !app.isTerminated,
              let id = app.bundleIdentifier, id != "com.openai.codex", !id.hasPrefix("com.openai.codex."),
              id != Bundle.main.bundleIdentifier, !["com.apple.loginwindow", "com.apple.SecurityAgent"].contains(id),
              let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let current = Self.sourceID(source), !["com.apple.keylayout.ABC", "com.apple.keylayout.US"].contains(current),
              let abc = Self.englishSource(),
              let abcID = Self.sourceID(abc), current != abcID else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.15)
        let window = Self.axElement(root, kAXFocusedWindowAttribute)
        let field = Self.axElement(root, kAXFocusedUIElementAttribute)
        let weChatWindow = id == "com.tencent.xinWeChat" ? DraftDestination.frontWindowID(app.processIdentifier) : nil
        if weChatWindow != nil {
            if let field, !Self.weChatField(field) { return nil }
        } else {
            guard window != nil, let field, Self.ordinaryField(field), !Self.hasMarkedText(field) else { return nil }
        }
        return Target(app: app, root: root, window: window, weChatWindow: weChatWindow, field: field,
                      source: source, sourceID: current, abc: abc, abcID: abcID)
    }

    private static func weChatField(_ field: AXUIElement) -> Bool {
        guard !hasMarkedText(field), axRead(field, "AXProtectedContent") as? Bool != true,
              !(axRead(field, kAXSubroleAttribute) as? String ?? "").lowercased().contains("secure") else { return false }
        let role = axRead(field, kAXRoleAttribute) as? String ?? ""
        return ordinaryField(field) || ["AXGroup", "AXWindow", "AXWebArea", "AXScrollArea", "AXUnknown"].contains(role)
    }

    private static func axRead(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
    }
    private static func axElement(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let v = axRead(e, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    private static func ordinaryField(_ e: AXUIElement) -> Bool {
        let role = axRead(e, kAXRoleAttribute) as? String ?? ""
        let subrole = (axRead(e, kAXSubroleAttribute) as? String ?? "").lowercased()
        return [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role) &&
            !subrole.contains("secure") && !subrole.contains("password") &&
            axRead(e, "AXDOMInputType") as? String != "password" &&
            axRead(e, "AXProtectedContent") as? Bool != true && axRead(e, "AXReadOnly") as? Bool != true &&
            axRead(e, "AXEditable") as? Bool != false
    }

    private static func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
        guard let ptr = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
    }
    private static func sourceID(_ source: TISInputSource) -> String? { property(source, kTISPropertyInputSourceID) as? String }
    private static func currentSourceID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return sourceID(source)
    }
    private static func englishSource() -> TISInputSource? {
        for id in ["com.apple.keylayout.ABC", "com.apple.keylayout.US"] {
            let filter: [String: Any] = [kTISPropertyInputSourceID as String: id,
                kTISPropertyInputSourceIsEnabled as String: true, kTISPropertyInputSourceIsSelectCapable as String: true]
            guard let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() else { continue }
            if let first = (list as NSArray).firstObject { return (first as! TISInputSource) }
        }
        return nil
    }

    private func codexInput() -> Bool? {
        guard #available(macOS 14.2, *) else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        if count == 0 { return false }
        var processes = [AudioObjectID](repeating: 0, count: count)
        let status = processes.withUnsafeMutableBufferPointer {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return nil }
        var complete = true
        for obj in processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
            guard let running = Self.audioUInt32(obj, kAudioProcessPropertyIsRunningInput) else { complete = false; continue }
            guard running == 1 else { continue }
            var identifier: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout.size(ofValue: identifier))
            address.mSelector = kAudioProcessPropertyBundleID
            if AudioObjectGetPropertyData(obj, &address, 0, nil, &bundleSize, &identifier) == noErr,
               let id = identifier?.takeRetainedValue() as String?,
               id == "com.openai.codex" || id.hasPrefix("com.openai.codex.") { return true }
            if let pid = Self.audioUInt32(obj, kAudioProcessPropertyPID), let codexPath {
                var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
                if proc_pidpath(pid_t(bitPattern: pid), &path, UInt32(path.count)) > 0,
                   String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).hasPrefix(codexPath + "/") { return true }
            }
        }
        return complete ? false : nil
    }
    private static func audioUInt32(_ object: AudioObjectID, _ key: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
