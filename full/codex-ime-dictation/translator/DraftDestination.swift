import AppKit
import ApplicationServices
import Carbon

// AppKit requests this flavor when the receiving app reads a Paste. Keep the
// temporary board alive through the read, even in editors with no accessible caret.
private final class PasteText: NSObject, NSPasteboardItemDataProvider {
    private let text: String
    private let lock = NSLock()
    private var supplied = false
    init(_ text: String) { self.text = text }
    var wasRead: Bool { lock.lock(); defer { lock.unlock() }; return supplied }
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .string, item.setString(text, forType: type) else { return }
        lock.lock(); supplied = true; lock.unlock()
    }
}

@MainActor
final class DraftDestination: NSObject {
    enum Receipt { case verified, pasted, typed }
    enum DeliveryError: String, LocalizedError {
        case permissions, noEditor, selectedText, focusChanged, clipboardBusy, unconfirmed
        var errorDescription: String? {
            switch self {
            case .permissions: return "請喺系統設定授予裝置控制（輔助使用）權限。"
            case .noEditor: return "請將游標放入要輸入嘅文字框。"
            case .selectedText: return "文字仍在組字或已被選取。請先將游標放喺想插入嘅位置。"
            case .focusChanged: return "輸入位置已改變。你可以複製結果，再貼到想要嘅位置。"
            case .clipboardBusy: return "剪貼簿剛有改動，今次譯文已保留。"
            case .unconfirmed: return "已嘗試輸入，請先睇原本嘅草稿，再決定是否複製。"
            }
        }
    }
    private let application: NSRunningApplication
    private let appElement: AXUIElement
    private let window: AXUIElement?
    private let windowID: CGWindowID?
    private let documentID: Int?
    private let editor: AXUIElement?
    private let caret: Int?
    private let fallbackFocus: AXUIElement?
    private var invalidated = false
    private var used = false
    private var inputMonitor: Any?

    private init(application: NSRunningApplication, root: AXUIElement, window: AXUIElement?, windowID: CGWindowID?,
                 editor: AXUIElement?, caret: Int?) {
        self.application = application
        self.appElement = root
        self.window = window
        self.windowID = windowID
        self.documentID = window.flatMap { Self.metadata($0, kAXDocumentAttribute) }
        self.editor = editor
        self.caret = caret
        self.fallbackFocus = editor == nil ? Self.element(root, kAXFocusedUIElementAttribute) : nil
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activationChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        // Collapsed selections are not exposed by every web editor. A click or
        // another typed key still invalidates the destination. Read no key contents.
        inputMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidated = true }
        }
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
    }
    private func stopWatchingInput() {
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor); self.inputMonitor = nil }
    }
    @objc private func activationChanged(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if app.processIdentifier != application.processIdentifier,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != application.processIdentifier { invalidated = true }
    }

    static func capture(expectedPID: pid_t) throws -> DraftDestination {
        guard AXIsProcessTrusted() else { throw DeliveryError.permissions }
        guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == expectedPID,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier, !app.isTerminated,
              !["com.apple.loginwindow","com.apple.SecurityAgent","com.apple.ScreenSaver.Engine"].contains(id)
        else { throw DeliveryError.noEditor }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        let editor = try focusedEditor(root, preparing: app)
        let win = element(root,kAXFocusedWindowAttribute)
        let number = win == nil ? frontWindowID(app.processIdentifier) : nil
        guard win != nil || number != nil || editor != nil else { throw DeliveryError.noEditor }
        let target = DraftDestination(application:app,root:root,window:win,windowID:number,editor:editor,
                                      caret:editor.flatMap { selection($0)?.location })
        try target.verifyDestination()
        return target
    }

    static func focusedEditor(_ root: AXUIElement, preparing app: NSRunningApplication? = nil) throws -> AXUIElement? {
        var focus = element(root,kAXFocusedUIElementAttribute)
        if focus.map(isText) != true, let url = app?.bundleURL,
           FileManager.default.fileExists(atPath:url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path),
           AXUIElementSetAttributeValue(root,"AXManualAccessibility" as CFString,kCFBooleanTrue) == .success {
            focus = element(root,kAXFocusedUIElementAttribute)
        }
        return try checkedEditor(focus)
    }

    private static func isText(_ e: AXUIElement) -> Bool {
        let role = attribute(e,kAXRoleAttribute) as? String ?? ""
        return [kAXTextAreaRole,kAXTextFieldRole,kAXComboBoxRole].contains(role) ||
               bool(e,"AXEditable") == true || bool(e,"AXDOMContentEditable") == true
    }
    private static func checkedEditor(_ focused: AXUIElement?) throws -> AXUIElement? {
        var current = focused
        for _ in 0..<5 {
            guard let e = current else { break }
            let role = attribute(e,kAXRoleAttribute) as? String ?? ""
            let subrole = (attribute(e,kAXSubroleAttribute) as? String ?? "").lowercased()
            let type = (attribute(e,"AXDOMInputType") as? String ?? "").lowercased()
            guard !subrole.contains("secure"), !subrole.contains("password"), type != "password",
                  bool(e,"AXProtectedContent") != true, bool(e,kAXEnabledAttribute) != false
            else { throw DeliveryError.noEditor }
            if isText(e) {
                guard bool(e,"AXReadOnly") != true, bool(e,"AXEditable") != false else { throw DeliveryError.noEditor }
                guard !hasMarkedText(e), (selection(e)?.length ?? 0) == 0 else { throw DeliveryError.selectedText }
                return e
            }
            // WebKit can expose an unfocused toolbar button as the focused
            // element. Follow its parents only when the web area owns focus.
            if role == kAXButtonRole, bool(e, kAXFocusedAttribute) == false {
                var parent = element(e, kAXParentAttribute)
                for _ in 0..<6 {
                    guard let node = parent, bool(node, "AXProtectedContent") != true,
                          bool(node, kAXEnabledAttribute) != false, bool(node, "AXReadOnly") != true else { break }
                    let kind = attribute(node, kAXRoleAttribute) as? String
                    if kind == "AXWebArea", bool(node, kAXFocusedAttribute) == true {
                        guard !hasMarkedText(node), (selection(node)?.length ?? 0) == 0 else { throw DeliveryError.selectedText }
                        return nil
                    }
                    guard kind == kAXGroupRole || kind == kAXScrollAreaRole else { break }
                    parent = element(node, kAXParentAttribute)
                }
            }
            if [kAXButtonRole,kAXCheckBoxRole,kAXRadioButtonRole,kAXSliderRole,kAXPopUpButtonRole,
                kAXMenuRole,kAXMenuItemRole,"AXLink"].contains(role) { throw DeliveryError.noEditor }
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            current = element(e,kAXParentAttribute)
        }
        // A canvas, web view or custom editor may only expose a container. A
        // targeted Paste uses its real keyboard responder without guessing a caret.
        return nil
    }
    static func frontWindowID(_ pid: pid_t) -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID)
                as? [[String:Any]] else { return nil }
        return list.first(where: { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid &&
                                   ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 })?[kCGWindowNumber as String]
                                   .flatMap { ($0 as? NSNumber)?.uint32Value }
    }
    var speechWindow: SpeechWindow? {
        guard let number = windowID ?? Self.frontWindowID(application.processIdentifier) else { return nil }
        return SpeechWindow(process: application.processIdentifier, number: number, document: documentID,
                            title: window.flatMap { Self.metadata($0, kAXTitleAttribute) })
    }

    private func sameWindow() -> Bool {
        guard !invalidated, !application.isTerminated,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier else { return false }
        if let window {
            guard let current = Self.element(appElement,kAXFocusedWindowAttribute), CFEqual(current,window) else { return false }
            if let documentID, let now = Self.metadata(current,kAXDocumentAttribute), documentID != now { return false }
        } else if let windowID, Self.frontWindowID(application.processIdentifier) != windowID { return false }
        return true
    }
    private func verifyDestination() throws {
        try Task.checkCancellation()
        guard !IsSecureEventInputEnabled(), sameWindow() else { throw DeliveryError.focusChanged }
        let focus = Self.element(appElement, kAXFocusedUIElementAttribute)
        let now = try Self.checkedEditor(focus)
        if let fallbackFocus {
            guard let focus, CFEqual(fallbackFocus, focus) else { throw DeliveryError.focusChanged }
        }
        if let editor, let now {
            guard CFEqual(editor,now) else { throw DeliveryError.focusChanged }
            if let caret, let range = Self.selection(now), range.location != caret { throw DeliveryError.focusChanged }
        } else if editor != nil && now == nil && inputMonitor == nil { throw DeliveryError.focusChanged }
    }

    func deliverInPlace(_ text: String) async throws -> Receipt {
        guard !used, !text.isEmpty else { throw DeliveryError.unconfirmed }
        used = true
        try verifyDestination()
        let board = NSPasteboard.general
        if #available(macOS 15.4, *), board.accessBehavior != .alwaysAllow {
            // A programmatic read can show a privacy sheet and move the focus.
            // Preserve the clipboard and type directly under that access setting.
            return try await typeWithoutClipboard(text)
        }
        let previous: ClipboardSnapshot
        do { previous = try ClipboardSnapshot(board) }
        catch {
            // Keep large, promised or protected clipboard items untouched.
            return try await typeWithoutClipboard(text)
        }
        try verifyDestination()
        guard board.changeCount == previous.count else { throw DeliveryError.clipboardBusy }
        let marker = NSPasteboard.PasteboardType("local.codex-dictation.paste-owner")
        let token = UUID().uuidString
        let item = NSPasteboardItem(), provider = PasteText(text)
        guard item.setDataProvider(provider, forTypes:[.string]), item.setString(token,forType:marker),
              item.setData(Data(),forType:.init("org.nspasteboard.TransientType")) else {
            return try await typeWithoutClipboard(text)
        }
        let empty = board.prepareForNewContents(with:.currentHostOnly)
        guard board.changeCount == empty else { throw DeliveryError.clipboardBusy }
        guard board.writeObjects([item]) else {
            previous.restore(board,ifOwned:empty)
            return try await typeWithoutClipboard(text)
        }
        let owned = board.changeCount
        defer {
            if board.changeCount == owned, board.string(forType:marker) == token { previous.restore(board,ifOwned:owned) }
            withExtendedLifetime(provider) {}
        }
        try verifyDestination()
        guard board.changeCount == owned else { throw DeliveryError.clipboardBusy }
        let source = CGEventSource(stateID:.privateState)
        guard let down = CGEvent(keyboardEventSource:source,virtualKey:CGKeyCode(kVK_ANSI_V),keyDown:true),
              let up = CGEvent(keyboardEventSource:source,virtualKey:CGKeyCode(kVK_ANSI_V),keyDown:false) else {
            throw DeliveryError.unconfirmed
        }
        down.flags = .maskCommand; up.flags = .maskCommand
        stopWatchingInput()
        down.postToPid(application.processIdentifier); up.postToPid(application.processIdentifier)
        var firstRead: TimeInterval?
        for _ in 0..<42 {
            if sameWindow(), canVerify(text) { return .verified }
            if provider.wasRead {
                let now = ProcessInfo.processInfo.systemUptime
                if let firstRead, now - firstRead >= 0.30 { return .pasted }
                if firstRead == nil { firstRead = now }
            }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        // Do not post a second copy after an ambiguous first attempt.
        if provider.wasRead { return .pasted }
        throw DeliveryError.unconfirmed
    }

    private func canVerify(_ text: String) -> Bool {
        guard let editor, let caret,
              let focused = Self.element(appElement,kAXFocusedUIElementAttribute), CFEqual(focused,editor),
              let selected = Self.selection(editor), selected.length == 0 else { return false }
        let n = (text as NSString).length
        let end = caret.addingReportingOverflow(n)
        guard !end.overflow, selected.location == end.partialValue else { return false }
        var span = CFRange(location:caret,length:n)
        var returned: CFTypeRef?
        guard let value = AXValueCreate(.cfRange,&span),
              AXUIElementCopyParameterizedAttributeValue(editor,kAXStringForRangeParameterizedAttribute as CFString,value,&returned) == .success
        else { return false }
        return (returned as? String) == text
    }

    private func typeWithoutClipboard(_ text: String) async throws -> Receipt {
        try verifyDestination()
        // Native single-line controls can implement text insertion directly. Web editors
        // need their normal input events so their form state receives the change.
        if let editor, caret != nil, Self.attribute(editor,kAXRoleAttribute) as? String == kAXTextFieldRole {
            var current: AXUIElement? = editor
            var web = false
            for _ in 0..<16 {
                guard let e = current else { break }
                if Self.attribute(e,kAXRoleAttribute) as? String == "AXWebArea" { web = true; break }
                current = Self.element(e,kAXParentAttribute)
            }
            var writable = DarwinBoolean(false)
            if !web, AXUIElementIsAttributeSettable(editor,kAXSelectedTextAttribute as CFString,&writable) == .success,
               writable.boolValue, AXUIElementSetAttributeValue(editor,kAXSelectedTextAttribute as CFString,text as CFString) == .success {
                stopWatchingInput()
                for _ in 0..<6 {
                    if sameWindow(), canVerify(text) { return .verified }
                    try await Task.sleep(nanoseconds:40_000_000)
                }
                return .typed
            }
        }
        // Post Unicode text only. The events never use a Return key or send command.
        let source = CGEventSource(stateID:.privateState)
        var units: [UniChar] = []
        var packets: [(CGEvent, CGEvent)] = []
        func pack() throws {
            guard !units.isEmpty else { return }
            guard let down = CGEvent(keyboardEventSource:source,virtualKey:0,keyDown:true),
                  let up = CGEvent(keyboardEventSource:source,virtualKey:0,keyDown:false) else { throw DeliveryError.unconfirmed }
            down.flags = []; up.flags = []
            units.withUnsafeBufferPointer { p in
                down.keyboardSetUnicodeString(stringLength:p.count,unicodeString:p.baseAddress!)
                up.keyboardSetUnicodeString(stringLength:p.count,unicodeString:p.baseAddress!)
            }
            packets.append((down,up)); units.removeAll(keepingCapacity:true)
        }
        for scalar in text.unicodeScalars {
            let encoded = String(scalar).utf16
            if units.count + encoded.count > 16 { try pack() }
            units.append(contentsOf:encoded)
        }
        try pack()
        try verifyDestination()
        stopWatchingInput()
        for (down,up) in packets {
            guard sameWindow(), !IsSecureEventInputEnabled() else { throw DeliveryError.unconfirmed }
            down.postToPid(application.processIdentifier); up.postToPid(application.processIdentifier)
        }
        for _ in 0..<6 {
            if sameWindow(), canVerify(text) { return .verified }
            try await Task.sleep(nanoseconds:40_000_000)
        }
        return .typed
    }

    private static func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(e, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func metadata(_ e: AXUIElement, _ name: String) -> Int? {
        if let text = attribute(e, name) as? String, !text.isEmpty { return text.hashValue }
        return nil
    }

    private static func bool(_ e: AXUIElement, _ name: String) -> Bool? { attribute(e, name) as? Bool }

    private static func selection(_ e: AXUIElement) -> CFRange? {
        textRange(e, kAXSelectedTextRangeAttribute)
    }

    private static func hasMarkedText(_ e: AXUIElement) -> Bool {
        (textRange(e, "AXMarkedTextRange")?.length ?? 0) > 0
    }

    private static func textRange(_ e: AXUIElement, _ name: String) -> CFRange? {
        guard let value = attribute(e, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let ax = value as! AXValue
        var range = CFRange()
        return AXValueGetType(ax) == .cfRange && AXValueGetValue(ax, .cfRange, &range) && range.location >= 0 && range.location != NSNotFound && range.length >= 0 ? range : nil
    }

    // Snapshot complete items (including rich formats), or leave the clipboard alone.
    private struct ClipboardSnapshot {
        let count: Int
        let items: [NSPasteboardItem]
        init(_ board: NSPasteboard) throws {
            count = board.changeCount
            var copies: [NSPasteboardItem] = []
            var remaining = 8 * 1024 * 1024
            let originals = board.pasteboardItems ?? []
            guard !(originals.isEmpty && !(board.types ?? []).isEmpty), originals.count <= 32 else { throw DeliveryError.clipboardBusy }
            for original in originals {
                let types = original.types
                guard types.count <= 40, !types.contains(where: {
                    let type = $0.rawValue.lowercased()
                    return type.contains("concealed") || type.contains("transienttype") || type.contains("promised")
                }) else { throw DeliveryError.clipboardBusy }
                let copy = NSPasteboardItem()
                for type in types {
                    guard let data = original.data(forType: type), data.count <= remaining,
                          copy.setData(data, forType: type) else { throw DeliveryError.clipboardBusy }
                    remaining -= data.count
                }
                copies.append(copy)
            }
            guard board.changeCount == count else { throw DeliveryError.clipboardBusy }
            items = copies
        }
        func restore(_ board: NSPasteboard, ifOwned owner: Int) {
            guard board.changeCount == owner else { return }
            let emptyCount = board.prepareForNewContents(with: .currentHostOnly)
            if !items.isEmpty && board.changeCount == emptyCount { board.writeObjects(items) }
        }
    }
}
