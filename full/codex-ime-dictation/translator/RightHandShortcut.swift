import AppKit
import Carbon
import CoreGraphics

// Only shortcut choices are stored. No keyboard text is monitored.
struct RelayBindings: Codable, Equatable {
    static let preference = "shortcutModifiers.v1"
    static let modifiers: [(bit: UInt64, symbol: String, side: String)] = [
        (0x01, "⌃", "Left"), (0x20, "⌥", "Left"), (0x08, "⌘", "Left"), (0x02, "⇧", "Left"),
        (0x2000, "⌃", "Right"), (0x40, "⌥", "Right"), (0x10, "⌘", "Right"), (0x04, "⇧", "Right")
    ]
    static let all = modifiers.reduce(UInt64(0)) { $0 | $1.bit }
    var original: UInt64 = 0
    var speech: UInt64 = 0x10 | 0x40
    var screen: UInt64 = 0x01 | 0x20
    var external: UInt64 = 0x2000 | 0x40

    // Missing in Beta 14 defaults. A key code of zero is the letter A.
    var mainKeys: [Int: UInt32]? = nil
    var masks: [UInt64] { [original, speech, screen, external] }
    func modifierOnly(_ row: Int) -> UInt64 { mainKeys?[row] == nil ? masks[row] : 0 }
    var systemChords: [Int: SystemChord] {
        var result: [Int: SystemChord] = [:]
        for (row, code) in mainKeys ?? [:] where masks.indices.contains(row) {
            result[row] = SystemChord(key: code, flags: masks[row])
        }
        return result
    }

    enum Issue { case invalid, conflict, unsafeKey, reserved }
    var issue: Issue? {
        let chords = systemChords
        guard chords.count == (mainKeys?.count ?? 0),
              masks.allSatisfy({ $0 & ~Self.all == 0 }) else { return .invalid }
        guard chords.values.allSatisfy(\.valid) else { return .unsafeKey }
        if chords.values.contains(where: \.reserved) { return .reserved }
        guard Set(chords.values).count == chords.count else { return .conflict }
        let values = masks.indices.map(modifierOnly)
        for (i, mask) in values.enumerated() where mask != 0 {
            // A single Shift is too easy to trigger while typing. Right Option
            // alone always belongs to the original native dictation path.
            let single = i == 0 && mask.nonzeroBitCount == 1 && mask & 0x46 == 0
            guard mask & ~Self.all == 0, single || mask.nonzeroBitCount == 2 else { return .invalid }
            // A hold that starts while the user is still assembling a longer
            // shortcut would open the mic. Carbon accepts modifiers on either side.
            if i < 2 {
                let prefix = SystemChord.modifiers(mask)
                if chords.values.contains(where: { $0.modifiers & prefix == prefix }) { return .conflict }
            }
            for other in values.prefix(i) where other != 0 {
                let overlap = mask & other
                if overlap == mask || overlap == other { return .conflict }
            }
        }
        return nil
    }

    static func load(_ defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: preference),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.issue == nil else { return Self() }
        return value
    }

    @discardableResult func save(_ defaults: UserDefaults) -> Bool {
        guard issue == nil, let data = try? JSONEncoder().encode(self) else { return false }
        defaults.set(data, forKey: Self.preference)
        return true
    }
}

/// The modifier flags here are the side-specific NX device flags carried by Quartz.
/// Caps Lock is a typing setting, so a latched Caps Lock is compatible with the chord.
struct RightHandShortcutState {
    enum Action: Equatable { case down, up, cancel }
    private enum Mode { case ready, partial, held, blocked }
    private var mode = Mode.ready
    var isHeld: Bool { mode == .held }

    static let leftControl: UInt64 = 0x01
    static let leftOption: UInt64 = 0x20
    static let rightCommand: UInt64 = 0x10
    static let rightOption: UInt64 = 0x40
    static let rightControl: UInt64 = 0x2000
    private let required: UInt64
    private let incompatible: UInt64

    init(mask: UInt64 = rightCommand | rightOption) {
        required = mask
        var excluded = (RelayBindings.all & ~mask) | CGEventFlags.maskSecondaryFn.rawValue
        for (pair, flag): (UInt64, CGEventFlags) in [(0x2001, .maskControl), (0x60, .maskAlternate),
                                                      (0x18, .maskCommand), (0x06, .maskShift)] {
            if mask & pair == 0 { excluded |= flag.rawValue }
        }
        incompatible = excluded
    }

    mutating func replaceBaseline(flags: UInt64) -> Action? {
        let wasHeld = mode == .held
        mode = flags & required == 0 ? .ready : .blocked
        return wasHeld ? .cancel : nil
    }

    mutating func modifiers(_ flags: UInt64) -> Action? {
        let right = flags & required
        if right == 0 {
            let wasHeld = mode == .held
            mode = .ready
            return wasHeld ? .up : nil
        }
        if flags & incompatible != 0 {
            let wasHeld = mode == .held
            mode = .blocked
            return wasHeld ? .cancel : nil
        }
        if mode == .blocked { return nil }
        if right == required {
            if mode == .held { return nil }
            mode = .held
            return .down
        }
        if mode == .held {
            mode = .blocked
            return .up
        }
        mode = .partial
        return nil
    }

    mutating func otherKeyDown() -> Action? {
        switch mode {
        case .held:
            mode = .blocked
            return .cancel
        case .partial:
            mode = .blocked
            return nil
        case .ready, .blocked:
            return nil
        }
    }
}

@MainActor
private final class RightHandTapContext {
    weak var owner: RightHandShortcut?
    init(_ owner: RightHandShortcut) { self.owner = owner }
}

private final class RightHandTapRegistration {
    let port: CFMachPort
    let source: CFRunLoopSource
    let context: Unmanaged<RightHandTapContext>

    @MainActor init?(owner: RightHandShortcut) {
        let context = Unmanaged.passRetained(RightHandTapContext(owner))
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap,
                                          options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, pointer in
            if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                return Unmanaged.passUnretained(event)
            }
            if let pointer {
                let box = Unmanaged<RightHandTapContext>.fromOpaque(pointer).takeUnretainedValue()
                // This tap is attached only to the main run loop. Read no character,
                // virtual key code or keyboard text, including for unrelated keys.
                let flags: UInt64 = type == .flagsChanged ? event.flags.rawValue : 0
                MainActor.assumeIsolated {
                    box.owner?.receive(type, flags: flags)
                }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: context.toOpaque()) else { context.release(); return nil }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            context.release()
            return nil
        }
        self.context = context
        self.port = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    deinit {
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopSourceInvalidate(source)
        CFMachPortInvalidate(port)
        context.release()
    }
}

@MainActor
final class RightHandShortcut: NSObject {
    private let onDown: () -> Void
    private let onUp: () -> Void
    private let onCancel: () -> Void
    private let onScreen: () -> Void
    private let onOriginal: () -> Bool
    private var soloHeld = false
    private var soloBlocked = false
    private var soloRecording = false
    private var soloWait: DispatchWorkItem?
    private var registration: RightHandTapRegistration?
    private var state = RightHandShortcutState()
    private var leftScreen = RightHandShortcutState(mask: RelayBindings().screen)
    private var screen = RightHandShortcutState(mask: RelayBindings().external)
    private var extra = RightHandShortcutState(mask: 0)
    private(set) var bindings = RelayBindings()
    var onExtraOriginal: () -> Bool = { false }
    private var extraWait: DispatchWorkItem?
    private var extraRecording = false

    private let systemKeys = SystemHotKeys()
    private(set) var unavailableRows: [Int] = []
    private var activeRow: Int?
    var isListening: Bool {
        guard let registration else { return false }
        return CGEvent.tapIsEnabled(tap: registration.port) && !sleeping && !inactiveSession
    }

    // Test and commit the actual global registration, without saving a
    // conflicting preference. Restoring at launch keeps any available rows.
    func apply(_ next: RelayBindings) -> [Int] {
        guard next.issue == nil else { return Array(next.masks.indices) }
        let failed = systemKeys.replace(with: next)
        guard failed.isEmpty else { return failed }
        if registration == nil { systemKeys.stop() }
        unavailableRows = []
        configure(next)
        return []
    }

    func configure(_ next: RelayBindings) {
        guard next.issue == nil, next != bindings else { return }
        bindings = next
        state = RightHandShortcutState(mask: next.modifierOnly(1))
        leftScreen = RightHandShortcutState(mask: next.modifierOnly(2))
        screen = RightHandShortcutState(mask: next.modifierOnly(3))
        extra = RightHandShortcutState(mask: next.modifierOnly(0))
        resetGesture()
    }
    private var generation: UInt64 = 0
    private var notifiedDown = false
    private var interruptionCheck: Timer?
    private var sleeping = false
    private var inactiveSession = false

    init(onDown: @escaping () -> Void, onUp: @escaping () -> Void, onCancel: @escaping () -> Void,
         onScreen: @escaping () -> Void = {}, onOriginal: @escaping () -> Bool = { false }) {
        self.onDown = onDown
        self.onUp = onUp
        self.onCancel = onCancel
        self.onScreen = onScreen
        self.onOriginal = onOriginal
        super.init()
        systemKeys.onEvent = { [weak self] row, down in
            self?.handleSystemKey(row, down: down)
        }
    }

    @discardableResult
    func start() -> Bool {
        guard CGPreflightListenEventAccess() else {
            if registration != nil { stop() }
            return false
        }
        if registration == nil || !unavailableRows.isEmpty {
            unavailableRows = systemKeys.replace(with: bindings, partial: true)
        }
        if let registration {
            if !sleeping && !inactiveSession && !isListening { CGEvent.tapEnable(tap: registration.port, enable: true) }
            return isListening
        }
        resetGesture()
        guard let tap = RightHandTapRegistration(owner: self) else { systemKeys.stop(); return false }
        registration = tap
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionLeft), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionEntered), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        return true
    }

    func stop() {
        systemKeys.stop()
        registration = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        sleeping = false
        inactiveSession = false
        resetGesture()
    }

    func handleSystemKey(_ row: Int, down: Bool) {
        guard !sleeping, !inactiveSession, bindings.systemChords[row] != nil else { return }
        if !down {
            guard activeRow == row else { return }
            endSystemKey(commit: !IsSecureEventInputEnabled())
            return
        }
        guard activeRow == nil, !IsSecureEventInputEnabled() else { return }
        // Suppress any modifier-only prefix and pending solo Option timers.
        resetGesture()
        activeRow = row
        if row == 0 {
            guard onExtraOriginal() else { activeRow = nil; return }
        } else if row == 1 { onDown() }
        watchForInterruption()
    }

    private func endSystemKey(commit: Bool) {
        guard let row = activeRow else { return }
        activeRow = nil
        interruptionCheck?.invalidate()
        interruptionCheck = nil
        if row >= 2 {
            if commit { onScreen() }
        } else if commit { onUp() } else { onCancel() }
    }

    fileprivate func receive(_ type: CGEventType, flags: UInt64) {
        guard let tap = registration else { return }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resetGesture()
            if !sleeping && !inactiveSession && CGPreflightListenEventAccess() {
                CGEvent.tapEnable(tap: tap.port, enable: true)
            }
            return
        }
        handleGestureEvent(type, flags: flags)
    }

    func handleGestureEvent(_ type: CGEventType, flags: UInt64) {
        guard !sleeping, !inactiveSession else { return }
        if let row = activeRow, let chord = bindings.systemChords[row] {
            if type == .flagsChanged {
                let held = SystemChord.modifiers(flags)
                if held != chord.modifiers {
                    endSystemKey(commit: held & ~chord.modifiers == 0 && !IsSecureEventInputEnabled())
                }
            } else if type == .keyDown { endSystemKey(commit: false) }
            return
        }
        handleOriginal(type, flags: flags)
        let extraAction: RightHandShortcutState.Action?
        let action: RightHandShortcutState.Action?
        let leftAction: RightHandShortcutState.Action?
        let screenAction: RightHandShortcutState.Action?
        switch type {
        case .flagsChanged:
            extraAction = extra.modifiers(flags)
            action = state.modifiers(flags)
            leftAction = leftScreen.modifiers(flags)
            screenAction = screen.modifiers(flags)
        case .keyDown:
            extraAction = extra.otherKeyDown()
            action = state.otherKeyDown()
            leftAction = leftScreen.otherKeyDown()
            screenAction = screen.otherKeyDown()
        default: return
        }
        if let extraAction {
            extraWait?.cancel(); extraWait = nil
            if extraAction == .down {
                let start = DispatchWorkItem { [weak self] in
                    guard let self, self.extra.isHeld, !IsSecureEventInputEnabled() else { return }
                    self.extraRecording = self.onExtraOriginal()
                    if self.extraRecording { self.watchForInterruption() }
                }
                extraWait = start
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: start)
            } else if extraRecording {
                extraRecording = false
                interruptionCheck?.invalidate(); interruptionCheck = nil
                if extraAction == .up { onUp() } else { onCancel() }
            }
        }
        let toggleScreen = screenAction == .up || leftAction == .up
        guard action != nil || toggleScreen else { return }
        // Keep mic startup and translation outside the system event tap. The
        // main dispatch queue preserves the order of very short press/release pairs.
        let ticket = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == ticket else { return }
            if toggleScreen, !IsSecureEventInputEnabled() { self.onScreen() }
            switch action {
            case .down:
                guard !IsSecureEventInputEnabled() else { self.resetGesture(); return }
                self.notifiedDown = true
                self.watchForInterruption()
                self.onDown()
            case .up:
                if self.notifiedDown { self.endNotification(commit: true) }
            case .cancel:
                if self.notifiedDown { self.endNotification(commit: false) }
            case nil: break
            }
        }
    }

    private func handleOriginal(_ type: CGEventType, flags: UInt64) {
        let option = RightHandShortcutState.rightOption
        let incompatible = CGEventFlags.maskCommand.rawValue | CGEventFlags.maskControl.rawValue |
            CGEventFlags.maskShift.rawValue | CGEventFlags.maskSecondaryFn.rawValue | (RelayBindings.all & ~option)
        if type == .keyDown || (type == .flagsChanged && flags & incompatible != 0) {
            soloWait?.cancel(); soloWait = nil
            if soloRecording { soloRecording = false; onCancel() }
            soloBlocked = soloHeld || (type == .flagsChanged && flags & option != 0)
        }
        guard type == .flagsChanged else { return }
        if flags & option == 0 {
            soloWait?.cancel(); soloWait = nil; soloBlocked = false; soloHeld = false
            if soloRecording { soloRecording = false; onUp() }
        } else if !soloHeld {
            soloHeld = true
            guard !soloBlocked, flags & incompatible == 0 else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.soloHeld, !self.soloBlocked, !IsSecureEventInputEnabled() else { return }
                self.soloRecording = self.onOriginal()
            }
            soloWait = work
            DispatchQueue.main.asyncAfter(deadline: .now()+0.30, execute: work)
        }
    }

    private func endNotification(commit: Bool) {
        interruptionCheck?.invalidate()
        interruptionCheck = nil
        notifiedDown = false
        if commit { onUp() } else { onCancel() }
    }

    private func watchForInterruption() {
        // Secure Input can mask a release without posting a tap-disabled event.
        // Ordinary modifier releases come from flagsChanged. A keyState bitmap
        // can read false for a held modifier even when its event flag is set.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.activeRow != nil || self.extraRecording || (self.notifiedDown && self.state.isHeld) else { return }
                let tapDisabled = self.registration.map { !CGEvent.tapIsEnabled(tap: $0.port) } ?? false
                if IsSecureEventInputEnabled() || tapDisabled { self.resetGesture() }
            }
        }
        interruptionCheck?.invalidate()
        interruptionCheck = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func resetGesture() {
        generation &+= 1
        endSystemKey(commit: false)
        let flags = CGEventSource.flagsState(.combinedSessionState).rawValue
        soloWait?.cancel(); soloWait = nil
        if soloRecording { soloRecording = false; onCancel() }
        extraWait?.cancel(); extraWait = nil
        if extraRecording {
            extraRecording = false
            interruptionCheck?.invalidate(); interruptionCheck = nil
            onCancel()
        }
        _ = extra.replaceBaseline(flags: flags)
        soloHeld = flags & RightHandShortcutState.rightOption != 0
        soloBlocked = soloHeld
        _ = state.replaceBaseline(flags: flags)
        _ = leftScreen.replaceBaseline(flags: flags)
        _ = screen.replaceBaseline(flags: flags)
        if notifiedDown { endNotification(commit: false) }
    }

    @objc private func willSleep() { sleeping = true; updatePowerState() }
    @objc private func didWake() { sleeping = false; updatePowerState() }
    @objc private func sessionLeft() { inactiveSession = true; updatePowerState() }
    @objc private func sessionEntered() { inactiveSession = false; updatePowerState() }

    private func updatePowerState() {
        guard let tap = registration else { return }
        resetGesture()
        if sleeping || inactiveSession {
            CGEvent.tapEnable(tap: tap.port, enable: false)
        } else if CGPreflightListenEventAccess() {
            CGEvent.tapEnable(tap: tap.port, enable: true)
        } else {
            stop()
        }
    }
}
