import AppKit
import Vision

enum ScreenText {
    enum Failure: LocalizedError {
        case noText, permission, capture
        var errorDescription: String? {
            switch self {
            case .noText: return "呢個範圍未認到文字。試吓放大文字，再圈近啲。"
            case .permission: return "macOS 未允許擷取畫面。喺「私隱與保安」開啟「聽寫翻譯」嘅螢幕錄製權限，再圈選一次。"
            case .capture: return "未能讀取你圈選嘅範圍，請再圈選一次。"
            }
        }
    }

    static func selectRegion() async throws -> Data {
        let manager = FileManager.default
        let dir = manager.temporaryDirectory.appendingPathComponent("SelectedText-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: dir) }
        let url = dir.appendingPathComponent("region.png")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-i", "-s", "-x", "-t", "png", url.path]
        task.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        task.standardError = errors
        try Task.checkCancellation()
        try task.run()
        do {
            while task.isRunning { try await Task.sleep(nanoseconds: 70_000_000) }
            try Task.checkCancellation()
        } catch {
            if task.isRunning { task.terminate(); task.waitUntilExit() }
            throw error
        }
        if task.terminationStatus != 0 || !manager.fileExists(atPath: url.path) {
            let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).lowercased()
            if detail.isEmpty || detail.contains("cancel") { throw CancellationError() }
            if !CGPreflightScreenCaptureAccess() { throw Failure.permission }
            throw Failure.capture
        }
        return try Data(contentsOf: url)
    }

    static func recognitionLocale(_ locale: Locale, in supported: [String]) -> String? {
        let language = locale.language
        return supported.first { Locale(identifier: $0).language.maximalIdentifier == language.maximalIdentifier }
            ?? supported.first {
                let candidate = Locale(identifier: $0).language
                return candidate.languageCode == language.languageCode && candidate.script == language.script
            }
    }

    static func recognitionRequest(source: Locale? = nil) throws -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.006
        request.usesLanguageCorrection = true
        let supported = try request.supportedRecognitionLanguages()
        if let source, let match = recognitionLocale(source, in: supported) {
            request.recognitionLanguages = [match]
        } else {
            request.automaticallyDetectsLanguage = true
            let preferred = ["zh-Hant", "en-US", "ja-JP", "zh-Hans", "ko-KR"].filter(supported.contains)
            request.recognitionLanguages = preferred + supported.filter { !preferred.contains($0) }
        }
        return request
    }

    static func lines(_ handler: VNImageRequestHandler, request: VNRecognizeTextRequest) throws -> [ScreenLine] {
        try handler.perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return ScreenLine(text: text, box: observation.boundingBox)
        }
    }

    static func recognize(_ image: Data, source: Locale? = nil) async throws -> String {
        try await ScreenReader(source: source).text(in: image)
    }
}

@MainActor
final class ScreenTranslation: NSObject, NSWindowDelegate {
    private let changed: () -> Void
    private let target: () -> LanguageChoice
    private let sourceLanguage: () -> Locale?
    private var task: Task<Void, Never>?
    private var request = UUID()
    private(set) var activity: String?
    private var currentTarget: LanguageChoice?
    private var original = ""
    private var translated = ""
    private lazy var panel = makePanel()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let body = NSTextView()
    private let copyButton = NSButton()
    private let accountButton = NSButton()
    private let permissionButton = NSButton()

    init(target: @escaping () -> LanguageChoice, source: @escaping () -> Locale? = { nil }, changed: @escaping () -> Void) {
        self.target = target
        self.sourceLanguage = source
        self.changed = changed
    }

    @objc func select() {
        guard task == nil else { return }
        panel.orderOut(nil)
        let selected = target()
        let originalLanguage = sourceLanguage()
        let id = UUID()
        request = id
        setActivity("圈選畫面文字")
        task = Task { [weak self] in
            guard let self else { return }
            defer { finish(id) }
            var source = ""
            do {
                // Allow the menu or the previous result panel to leave the selected area.
                try await Task.sleep(nanoseconds: 160_000_000)
                let pixels = try await ScreenText.selectRegion()
                try Task.checkCancellation()
                setActivity("辨認畫面文字")
                source = try await ScreenText.recognize(pixels, source: originalLanguage)
                try Task.checkCancellation()
                setActivity("翻譯畫面文字")
                let result = try await DraftTranslation.local(source, to: selected,
                    screenSource: originalLanguage ?? DraftTranslation.screenSource(source))
                try Task.checkCancellation()
                present(target: selected, source: source, result: result, note: "", permission: false)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, request == id else { return }
                let issue = error as? ScreenText.Failure
                let mayNeedPermission = issue == .permission || (issue == .noText && !CGPreflightScreenCaptureAccess())
                present(target: selected, source: source, result: "", note: error.localizedDescription,
                        permission: mayNeedPermission)
            }
        }
    }

    func cancel() {
        request = UUID()
        task?.cancel()
        task = nil
        setActivity(nil)
    }

    private func setActivity(_ value: String?) { activity = value; changed() }
    private func finish(_ id: UUID) {
        guard request == id else { return }
        task = nil
        setActivity(nil)
    }

    private func makePanel() -> NSPanel {
        let win = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 510, height: 285),
                          styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        win.title = "畫面翻譯"
        win.delegate = self
        win.isReleasedWhenClosed = false
        win.isFloatingPanel = true
        win.hidesOnDeactivate = false
        win.level = .floating
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        body.isEditable = false
        body.isRichText = false
        body.isVerticallyResizable = true
        body.autoresizingMask = [.width]
        body.textContainer?.widthTracksTextView = true
        body.font = .systemFont(ofSize: 17)
        body.textContainerInset = NSSize(width: 9, height: 8)
        body.setAccessibilityLabel("畫面文字或譯文")
        scroll.documentView = body
        func button(_ item: NSButton, _ title: String, _ action: Selector) {
            item.title = title; item.target = self; item.action = action; item.bezelStyle = .rounded
        }
        button(copyButton, "複製譯文", #selector(copyTranslation))
        button(accountButton, "用 Codex 譯圈選文字", #selector(useAccount))
        button(permissionButton, "螢幕錄製設定", #selector(openPermissions))
        let again = NSButton(title: "再圈選", target: self, action: #selector(select))
        let buttons = NSStackView(views: [copyButton, accountButton, permissionButton, again])
        let stack = NSStackView(views: [message, scroll, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = win.contentView!
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
            message.widthAnchor.constraint(equalTo: stack.widthAnchor), scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        win.minSize = NSSize(width: 400, height: 200)
        return win
    }

    private func present(target: LanguageChoice, source: String, result: String, note: String, permission: Bool, reviewed: Bool = false) {
        currentTarget = target; original = source; translated = result
        panel.title = "畫面翻譯 · " + target.name
        message.stringValue = note.isEmpty ? target.name : note
        body.string = result.isEmpty ? source : result
        body.scrollRangeToVisible(NSRange(location: 0, length: 0))
        copyButton.isHidden = result.isEmpty
        accountButton.isHidden = reviewed || source.isEmpty
        accountButton.title = result.isEmpty ? "用 Codex 譯圈選文字" : "用 Codex 校對呢段"
        accountButton.toolTip = result.isEmpty ? "傳送今次圈選嘅文字" : "傳送今次圈選嘅原文同初稿作校對"
        accountButton.isEnabled = true
        permissionButton.isHidden = !permission
        if !panel.isVisible {
            let mouse = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
                let bounds = screen.visibleFrame, size = panel.frame.size
                let x = max(bounds.minX, min(mouse.x + 12, bounds.maxX - size.width))
                let y = max(bounds.minY, min(mouse.y - size.height - 12, bounds.maxY - size.height))
                panel.setFrameOrigin(NSPoint(x: x, y: y))
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func copyTranslation() {
        guard !translated.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(translated, forType: .string)
    }

    @objc private func useAccount() {
        guard task == nil, !original.isEmpty, let selected = currentTarget else { return }
        let source = original, initial = translated, id = UUID()
        request = id; accountButton.isEnabled = false
        message.stringValue = "翻譯中…"
        setActivity("翻譯畫面文字")
        task = Task { [weak self] in
            guard let self else { return }
            defer { finish(id) }
            do {
                let result = try await AccountTranslation.translate(source, target: selected.name, reviewing: initial.isEmpty ? nil : initial)
                guard SpeechRevision.screenIssue(result, source: source, target: selected) == nil else { throw SpeechRevision.Failure.meaningChanged }
                try Task.checkCancellation()
                present(target: selected, source: source, result: result, note: "", permission: false, reviewed: true)
            } catch {
                guard !Task.isCancelled, request == id else { return }
                present(target: selected, source: source, result: initial, note: error.localizedDescription, permission: false)
            }
        }
    }

    @objc private func openPermissions() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
    func windowWillClose(_ notification: Notification) {
        cancel()
        original = ""; translated = ""; currentTarget = nil; body.string = ""
    }
}
