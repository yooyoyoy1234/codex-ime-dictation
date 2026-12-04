import AppKit
import Carbon
import CoreGraphics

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
    enum Gesture { case speech, screen, leftScreen }
    private let required: UInt64
    private let incompatible: UInt64

    init(_ gesture: Gesture = .speech) {
        let common: UInt64 = 0x01 | 0x08 | 0x20 | CGEventFlags.maskShift.rawValue | CGEventFlags.maskSecondaryFn.rawValue
        switch gesture {
        case .speech:
            required = Self.rightCommand | Self.rightOption
            incompatible = common | Self.rightControl | CGEventFlags.maskControl.rawValue
        case .leftScreen:
            required = Self.leftControl | Self.leftOption
            incompatible = (common & ~required) | Self.rightControl | Self.rightOption |
                Self.rightCommand | CGEventFlags.maskCommand.rawValue
        case .screen:
            required = Self.rightControl | Self.rightOption
            incompatible = common | Self.rightCommand | CGEventFlags.maskCommand.rawValue
        }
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
    private var leftScreen = RightHandShortcutState(.leftScreen)
    private var screen = RightHandShortcutState(.screen)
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
    }

    @discardableResult
    func start() -> Bool {
        guard CGPreflightListenEventAccess() else {
            if registration != nil { stop() }
            return false
        }
        if registration != nil { return true }
        resetGesture()
        guard let tap = RightHandTapRegistration(owner: self) else { return false }
        registration = tap
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionLeft), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(sessionEntered), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        return true
    }

    func stop() {
        registration = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        sleeping = false
        inactiveSession = false
        resetGesture()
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
        handleOriginal(type, flags: flags)
        let action: RightHandShortcutState.Action?
        let leftAction: RightHandShortcutState.Action?
        let screenAction: RightHandShortcutState.Action?
        switch type {
        case .flagsChanged:
            action = state.modifiers(flags)
            leftAction = leftScreen.modifiers(flags)
            screenAction = screen.modifiers(flags)
        case .keyDown:
            action = state.otherKeyDown()
            leftAction = leftScreen.otherKeyDown()
            screenAction = screen.otherKeyDown()
        default: return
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
            CGEventFlags.maskShift.rawValue | CGEventFlags.maskSecondaryFn.rawValue | 0x2039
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
                guard let self, self.notifiedDown, self.state.isHeld else { return }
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
        let flags = CGEventSource.flagsState(.combinedSessionState).rawValue
        soloWait?.cancel(); soloWait = nil
        if soloRecording { soloRecording = false; onCancel() }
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
