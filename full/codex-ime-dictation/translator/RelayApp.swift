import AppKit
import ApplicationServices
import OSLog
import AVFoundation
import Speech

@MainActor
private final class Relay: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Phase { case idle, recording, working }
    // Diagnostic milestones contain no audio, transcript, destination or key events.
    private let log = Logger(subsystem: "local.codexskills.dictationrelay", category: "Dictation")
    private let defaults = UserDefaults.standard
    private let speech = HoldSpeech()
    private lazy var keys = RightHandShortcut(onDown: { [weak self] in self?.pressed() },
        onUp: { [weak self] in self?.released() }, onCancel: { [weak self] in self?.cancelRecording() },
        onScreen: { [weak self] in self?.toggleLiveScreen() },
        onOriginal: { [weak self] in
            guard let self, self.phase == .idle,
                  NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").isEmpty else { return false }
            self.pressed(original: true)
            return self.phase == .recording
        })
    private lazy var shortcutWindow = ShortcutWindow()
    private let screenKeys = NSTextField(labelWithString: "")
    private let speechKeys = NSTextField(labelWithString: "")
    private var phase: Phase = .idle
    private var hasSpeechPermission = false
    private var activation: Task<Void, Never>?
    private var waitingForPrivacy = false
    private var requestedInputMonitoring = false
    private var sawMissingAccessibility = false
    private var requestedRelaunch = false
    private var pendingPrivacyCheck: Timer?
    private var activeRequest = UUID()
    private var job: Task<Void, Never>?
    private var origin: DraftDestination?
    private var originIssue = ""
    private var recentSpeech = RecentSpeech()
    private var recordingWindow: SpeechWindow?
    private var replyTone: ReplyTone {
        defaults.string(forKey: "replyTone").flatMap(ReplyTone.init(rawValue:)) ?? .polite
    }
    private var recordingTone = ReplyTone.polite
    private var recordingRevision = RevisionMode.off
    private var recordingOriginal = false
    private var pendingRevision: TranslationInput?
    private var deliveryNote = ""
    private let revisionInput = NSPopUpButton()
    private let toneInput = NSPopUpButton()
    private let toneRow = NSStackView()
    private let screenSourceInput = NSPopUpButton()
    private var screenSource: Locale? {
        defaults.string(forKey: "screenSourceLanguage").flatMap { $0.isEmpty ? nil : Locale(identifier: $0) }
    }
    private var pendingURL: URL?
    private lazy var voiceMessages: VoiceMessageWindow = VoiceMessageWindow(target: { [unowned self] in LanguageCatalog.target(self.targets.screen) },
        changed: { [weak self] in self?.voiceMessageChanged() })
    private lazy var whatsAppVoice: WhatsAppVoiceButton = WhatsAppVoiceButton(selected: { [weak self] note in
        self?.incomingVoice.manuallySelected(note); self?.voiceMessages.translate(note)
    },
        problem: { [weak self] in self?.showVoiceNotice($0) })
    private lazy var incomingVoice = IncomingVoiceMonitor(available:{ [weak self] in
        guard let self else { return false }
        return !voiceMessages.busy && !whatsAppVoice.selecting && phase == .idle && !liveScreen.selecting && screenTranslation.activity == nil
    },captionCovers:{ [weak self] point in self?.voiceMessages.captionCovers(point) ?? false },
      deliver:{ [weak self] note,since in self?.voiceMessages.translate(note,newerThan:since) })
    private var voiceNotice: NSPopover?
    private lazy var screenTranslation = ScreenTranslation(target: { [unowned self] in LanguageCatalog.target(self.targets.screen) },
        source: { [unowned self] in self.screenSource },
        changed: { [weak self] in self?.refreshStatus() })
    private lazy var liveScreen = LiveScreenTranslation(target: { [unowned self] in LanguageCatalog.target(self.targets.screen) },
        source: { [unowned self] in self.screenSource },
        changed: { [weak self] in self?.refreshStatus() })
    private var revisionMode: RevisionMode {
        defaults.string(forKey: "speechRevisionMode").flatMap(RevisionMode.init(rawValue:)) ?? .off
    }
    private var choice = LanguageCatalog.target(RelayUI.defaultTarget(for: RelayUI.displayLocale))
    private var mayUseAccount = false
    private var recordingLocale = RelayUI.displayLocale
    private var recordingLimit: Task<Void, Never>?

    private var status: NSStatusItem!
    private var preferences: NSWindow!
    private var recovery: NSWindow!
    private var reading: NSWindow?
    private let readingText = NSTextView()
    private let screenTarget = TargetLanguagePicker(title: RelayUI.text("Read in"), identifier: "screen-target")
    private let voiceTarget = TargetLanguagePicker(title: RelayUI.text("Reply in"), identifier: "voice-target")
    private lazy var welcome = WelcomeWindow { [weak self] next in self?.acceptLanguages(next) }
    private let spokenInput = NSPopUpButton()
    private let allowAccount = NSButton(checkboxWithTitle: RelayUI.text("Use my Codex account when an offline translation is unavailable"), target: nil, action: nil)
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let recoveryNote = NSTextField(wrappingLabelWithString: "")
    private let recoveryText = NSTextView()
    private let retryButton = NSButton()
    private var savedResult = ""
    private var pendingSource = ""
    private var pendingChoice: LanguageChoice?
    private var activity = ""
    private var recordingIssue: String?
    private let localeNames = RelayUI.displayLocale
    private lazy var systemSpeech = RelayUI.spokenIdentifier(preferred: Locale.preferredLanguages, available: HoldSpeech.availableLocales)

    private var targets: TranslationTargets { TranslationTargets(defaults: defaults) }
    private var spokenLocale: Locale {
        Locale(identifier: defaults.string(forKey:"speechLocale") ?? systemSpeech)
    }
    private var languagesChosen: Bool {
        defaults.bool(forKey: "languagesChosen") || defaults.bool(forKey: "holdTranslationSetupV3") ||
            defaults.bool(forKey: "setupDone") || defaults.string(forKey: "targetLanguage") != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        ScreenReader.prepare()
        keys.configure(RelayBindings.load(defaults))
        keys.onExtraOriginal = { [weak self] in
            guard let self, self.phase == .idle else { return false }
            self.pressed(original: true)
            return self.phase == .recording
        }
        buildSettings()
        buildRecovery()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        refreshStatus()
        whatsAppVoice.start()
        voiceMessages.retryAutomatic = { [weak self] note in self?.incomingVoice.retry(note) ?? false }
        incomingVoice.restore()
        refreshStatus()
        if languagesChosen {
            configureMonitors()
            enableTranslation()
        } else {
            showLanguages()
        }
        if let url = pendingURL { pendingURL = nil; application(NSApp, open: [url]) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showLanguages() }
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        if status != nil && languagesChosen { configureMonitors() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        incomingVoice.stop(); whatsAppVoice.stop(); voiceMessages.cancel()
        activation?.cancel(); pendingPrivacyCheck?.invalidate()
        liveScreen.stop(); screenTranslation.cancel(); keys.stop(); recordingLimit?.cancel(); job?.cancel(); speech.cancel()
    }

    private func configureMonitors() {
        _ = keys.start()
    }
    private func enableTranslation() {
        guard activation == nil else { return }
        activation = Task { [weak self] in
            guard let self else { return }
            defer { activation = nil }
            do {
                try await HoldSpeech.requestPermissions()
                hasSpeechPermission = true
                waitingForPrivacy = true
                if completePrivacySetup() { return }
                if !AXIsProcessTrusted() {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    _ = AXIsProcessTrustedWithOptions([key:true] as CFDictionary)
                }
                if completePrivacySetup() { return }
                if pendingPrivacyCheck == nil {
                    let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated { _ = self?.completePrivacySetup() }
                    }
                    pendingPrivacyCheck = timer
                    RunLoop.main.add(timer, forMode: .common)
                }
            } catch {
                hasSpeechPermission = false
                hint.stringValue = error.localizedDescription
                activity = "請完成語音授權"
                refreshStatus()
                showSettings()
            }
        }
    }

    private func completePrivacySetup() -> Bool {
        guard waitingForPrivacy else { return false }
        if !AXIsProcessTrusted() {
            sawMissingAccessibility = true
            privacyStatus("請開裝置控制", hint: "請喺 macOS「裝置控制和資料取用權限」（輔助使用）開啟 Codex Dictation Relay。")
            return false
        }
        if !keys.start() {
            if !CGPreflightListenEventAccess() {
                if !requestedInputMonitoring {
                    requestedInputMonitoring = true
                    _ = CGRequestListenEventAccess()
                }
                privacyStatus("請開輸入監察", hint: "波形選單 → 權限與快捷鍵 → 輸入監察，開啟 Codex Dictation Relay。")
                return false
            }
            if sawMissingAccessibility, !requestedRelaunch, !ProcessInfo.processInfo.arguments.contains("--refresh-grant"),
               phase == .idle, savedResult.isEmpty, pendingSource.isEmpty {
                // macOS can keep pre-approval keyboard access cached in this process.
                // Start a fresh instance only once, after the OS confirms the actual grant.
                requestedRelaunch = true
                privacyStatus("正在載入新授權", hint: "裝置控制已批准，正在重新開啟聽寫翻譯。")
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                configuration.activates = false
                configuration.arguments = ["--refresh-grant"]
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { running, _ in
                    Task { @MainActor in
                        if let running, !running.isTerminated, running.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                            NSApp.terminate(nil)
                        } else {
                            self.privacyStatus("請重開聽寫翻譯", hint: "裝置控制已批准。請退出再開「聽寫翻譯」。")
                        }
                    }
                }
            } else if !requestedRelaunch {
                privacyStatus("請重開聽寫翻譯", hint: "已授權但快捷鍵未啟動。請退出再開「聽寫翻譯」。")
            }
            return false
        }
        pendingPrivacyCheck?.invalidate(); pendingPrivacyCheck = nil
        waitingForPrivacy = false
        defaults.set(true,forKey:"holdTranslationSetupV3")
        if keys.unavailableRows.isEmpty { log.notice("Shortcut ready") }
        else { log.notice("Some shortcuts unavailable") }
        hint.stringValue = ""
        activity = ""; refreshStatus()
        if preferences.isVisible {
            preferences.orderOut(nil)
            if NSApp.isActive { NSApp.hide(nil) }
        }
        return true
    }
    private func privacyStatus(_ title: String, hint message: String) {
        guard activity != title else { return }
        activity = title
        hint.stringValue = message
        refreshStatus()
    }
    private func refreshStatus() {
        let symbol = phase == .recording ? "mic.fill" : (phase == .working ? "ellipsis.circle" : "waveform")
        status.button?.image = NSImage(systemSymbolName:symbol, accessibilityDescription:"聽寫翻譯")
        let liveStatus = liveScreen.selecting ? "圈選範圍" : (liveScreen.running ? "範圍翻譯中" : "")
        let statusText = screenTranslation.activity ?? (!activity.isEmpty ? activity : liveStatus)
        status.button?.title = statusText.isEmpty ? "" : " " + statusText
        let screen = keys.bindings.screenTitle
        let voice = keys.bindings.title(for: 1)
        screenKeys.stringValue = screen.isEmpty ? RelayUI.text("Select screen region…") : screen
        speechKeys.stringValue = voice.isEmpty ? "—" : voice
        status.button?.toolTip = RelayUI.text("Screen translation") + "  " + screenKeys.stringValue
        let menu = NSMenu()
        if !keys.unavailableRows.isEmpty {
            let names = keys.unavailableRows.map { keys.bindings.title(for: $0) }.joined(separator: ", ")
            let item = menu.addItem(withTitle: RelayUI.text("Shortcut unavailable. Choose another combination.") + " " + names,
                                    action: #selector(showShortcuts), keyEquivalent: "")
            item.target = self
        }
        if let recordingIssue {
            menu.addItem(withTitle: recordingIssue, action: nil, keyEquivalent: "")
            menu.addItem(.separator())
        }
        if !deliveryNote.isEmpty { menu.addItem(withTitle: deliveryNote, action: nil, keyEquivalent: "") }
        menu.autoenablesItems = false
        if !liveScreen.notice.isEmpty {
            menu.addItem(withTitle: liveScreen.notice, action: nil, keyEquivalent: "").isEnabled = false
        }
        if liveScreen.running || liveScreen.selecting {
            let stop = menu.addItem(withTitle: RelayUI.text("Stop screen translation"), action: #selector(stopLiveScreen), keyEquivalent: "")
            stop.target = self
        }
        let liveItem = menu.addItem(withTitle: RelayUI.text("Select screen region…"),
                                    action: #selector(startLiveScreen), keyEquivalent: "")
        liveItem.target = self; liveItem.isEnabled = !liveScreen.selecting && phase == .idle && screenTranslation.activity == nil
        if liveScreen.running {
            let read = menu.addItem(withTitle: RelayUI.text("Read full translation…"), action: #selector(readLive), keyEquivalent: "")
            read.target = self
        }
        if liveScreen.needsAccount {
            let account = menu.addItem(withTitle: "允許 Codex 補譯此範圍之後嘅新文字", action: #selector(allowLiveAccount), keyEquivalent: "")
            account.target = self
        }
        if liveScreen.canRetry {
            let retry = menu.addItem(withTitle: RelayUI.text("Retry missing translations"), action: #selector(retryLive), keyEquivalent: "")
            retry.target = self
        }
        let screenItem = menu.addItem(withTitle: RelayUI.text("Translate a screenshot…"), action: #selector(translateScreen), keyEquivalent: "")
        screenItem.target = self
        screenItem.isEnabled = phase == .idle && screenTranslation.activity == nil && !liveScreen.running && !liveScreen.selecting
        let automatic = menu.addItem(withTitle:RelayUI.text("Automatically translate new WhatsApp voice messages"),action:#selector(toggleIncomingVoice),keyEquivalent:"")
        automatic.target = self; automatic.state = incomingVoice.enabled ? .on : .off
        let note = menu.addItem(withTitle: RelayUI.text("Translate a WhatsApp voice message…"), action:#selector(pickVoiceMessage), keyEquivalent:"")
        note.target = self; note.isEnabled = !voiceMessages.busy
        menu.addItem(withTitle:RelayUI.text("Open WhatsApp voice message folder"),action:#selector(openVoiceFolder),keyEquivalent:"").target = self
        if voiceMessages.hasResult {
            let last = menu.addItem(withTitle:RelayUI.text("Show voice message translation"),action:#selector(showVoiceMessage),keyEquivalent:"")
            last.target = self
        }
        let file = menu.addItem(withTitle:RelayUI.text("Open audio file…"),action:#selector(openVoiceFile),keyEquivalent:"")
        file.target = self; file.isEnabled = !voiceMessages.busy
        let quick = menu.addItem(withTitle: RelayUI.text("Translation languages") + "…", action: #selector(showLanguages), keyEquivalent: "")
        quick.target = self
        let shortcuts = menu.addItem(withTitle: RelayUI.text("Keyboard shortcuts") + "…", action: #selector(showShortcuts), keyEquivalent: "")
        shortcuts.target = self
        shortcuts.isEnabled = phase == .idle && !liveScreen.selecting
        let diagnostic = menu.addItem(withTitle: RelayUI.text("Permissions & shortcuts"), action: nil, keyEquivalent: "")
        let checks = NSMenu()
        checks.autoenablesItems = false
        checks.delegate = self
        diagnostic.submenu = checks
        let configure = menu.addItem(withTitle:RelayUI.text("More settings…"), action:#selector(showSettings), keyEquivalent:"")
        configure.target = self
        if !savedResult.isEmpty || !pendingSource.isEmpty {
            let view = menu.addItem(withTitle:RelayUI.text("Show last result…"), action:#selector(showRecovery), keyEquivalent:"")
            view.target = self
            let copy = menu.addItem(withTitle: RelayUI.text("Copy last result"), action: #selector(copyResult), keyEquivalent: "")
            copy.target = self
            copy.isEnabled = phase == .idle
        }
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle:RelayUI.text("Quit"), action:#selector(quitApp),keyEquivalent:"")
        quit.target = self
        status.menu = menu
    }
    // Read permissions only when this submenu opens. No screen or audio is captured.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func entry(_ title: String, ready: Bool, pane: String) {
            let item = menu.addItem(withTitle: RelayUI.text(title) + " · " + RelayUI.text(ready ? "Allowed" : "Check access"),
                                    action: #selector(openPrivacy(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = pane
            item.image = NSImage(systemSymbolName: ready ? "checkmark.circle" : "exclamationmark.circle", accessibilityDescription: nil)
        }
        entry("Microphone", ready: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, pane: "Microphone")
        entry("Speech recognition", ready: SFSpeechRecognizer.authorizationStatus() == .authorized, pane: "SpeechRecognition")
        entry("Accessibility", ready: AXIsProcessTrusted(), pane: "Accessibility")
        entry("Input monitoring", ready: CGPreflightListenEventAccess(), pane: "ListenEvent")
        entry("Screen recording (optional)", ready: CGPreflightScreenCaptureAccess(), pane: "ScreenCapture")
        menu.addItem(.separator())
        let keyStatus = keys.isListening && CGPreflightListenEventAccess() && keys.unavailableRows.isEmpty ? "Shortcuts active" : "Check shortcuts"
        let keyItem = menu.addItem(withTitle: RelayUI.text(keyStatus), action: #selector(showShortcuts), keyEquivalent: "")
        keyItem.target = self
        keyItem.isEnabled = phase == .idle
        let retry = menu.addItem(withTitle: RelayUI.text("Recheck access"), action: #selector(recheckAccess), keyEquivalent: "")
        retry.target = self
        retry.isEnabled = phase == .idle
    }

    @objc private func openPrivacy(_ sender: NSMenuItem) {
        guard let pane = sender.representedObject as? String,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func recheckAccess() {
        guard phase == .idle else { return }
        guard languagesChosen else { showLanguages(); return }
        configureMonitors()
        refreshStatus()
        enableTranslation()
    }

    private func voiceMessageChanged() {
        guard status != nil else { return }
        whatsAppVoice.busy = voiceMessages.busy; refreshStatus()
    }
    private func showVoiceNotice(_ key:String) {
        guard let button = status.button else { return }
        voiceNotice?.close()
        let label = NSTextField(wrappingLabelWithString:RelayUI.text(key))
        label.font = .systemFont(ofSize:13)
        let controller = NSViewController()
        controller.view = NSView(frame:NSRect(x:0,y:0,width:260,height:56))
        label.frame = controller.view.bounds.insetBy(dx:10,dy:7)
        controller.view.addSubview(label)
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        voiceNotice = popover
        popover.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
    }
    @objc private func pickVoiceMessage() { whatsAppVoice.pick() }
    @objc private func openVoiceFolder() {
        do {
            let folder = try VoiceMessageArchive().prepareRoot()
            if !NSWorkspace.shared.open(folder) { showVoiceNotice("The voice message folder could not be opened.") }
        } catch { showVoiceNotice("The voice message folder could not be opened.") }
    }
    @objc private func toggleIncomingVoice() {
        let enable = !incomingVoice.enabled
        incomingVoice.setEnabled(enable)
        if !enable { voiceMessages.stopAutomatic() }
        refreshStatus()
    }
    @objc private func showVoiceMessage() { voiceMessages.showLast() }
    @objc private func openVoiceFile() { voiceMessages.chooseFile() }
    @objc private func startLiveScreen() {
        guard phase == .idle, screenTranslation.activity == nil else { return }
        liveScreen.select()
    }
    private func toggleLiveScreen() {
        if liveScreen.running || liveScreen.selecting { stopLiveScreen() } else { startLiveScreen() }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        if let file = urls.first(where: { $0.isFileURL }) {
            guard status != nil else { pendingURL = file; return }
            voiceMessages.readFile(file); return
        }
        for url in urls where url.scheme == "agent-screen-translate" && url.query == nil && url.fragment == nil && (url.path.isEmpty || url.path == "/") {
            guard status != nil else { pendingURL = url; continue }
            switch url.host {
            case "select": if !liveScreen.running && !liveScreen.selecting { startLiveScreen() }
            case "stop": stopLiveScreen()
            case "settings": if languagesChosen { showSettings() } else { showLanguages() }
            case "languages": showLanguages()
            default: break
            }
        }
    }
    @objc private func stopLiveScreen() { liveScreen.stop() }
    @objc private func allowLiveAccount() { liveScreen.enableAccountForRegion() }
    @objc private func readLive() {
        if reading == nil {
            let panel = NSWindow(contentRect: NSRect(x:0,y:0,width:560,height:320),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
            panel.title = "範圍譯文"; panel.isReleasedWhenClosed = false; panel.center()
            let scroll = NSScrollView(); scroll.hasVerticalScroller = true
            readingText.isEditable = false; readingText.isRichText = false; readingText.isVerticallyResizable = true
            readingText.autoresizingMask = [.width]; readingText.textContainer?.widthTracksTextView = true
            readingText.font = .systemFont(ofSize:16); readingText.textContainerInset = NSSize(width:14,height:12)
            scroll.documentView = readingText; panel.contentView = scroll; reading = panel
        }
        readingText.string = liveScreen.fullText.isEmpty ? "等候所選範圍出現文字…" : liveScreen.fullText
        NSApp.activate(ignoringOtherApps:true); reading?.makeKeyAndOrderFront(nil)
    }
    @objc private func retryLive() { liveScreen.retryMissing() }
    @objc private func translateScreen() {
        guard phase == .idle else { return }
        screenTranslation.select()
    }
    @objc private func quitApp() { NSApp.terminate(nil) }

    private func pressed(original: Bool = false) {
        guard phase == .idle, screenTranslation.activity == nil, !liveScreen.selecting else { return }
        guard let startPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              startPID != ProcessInfo.processInfo.processIdentifier else { return }
        guard hasSpeechPermission else {
            showSettings()
            hint.stringValue = "首次使用請按「儲存設定」，允許咪高峰及語音辨識，之後再按住兩個掣。"
            return
        }
        recordingIssue = nil
        activeRequest = UUID()
        deliveryNote = ""
        recordingLocale = spokenLocale
        recordingOriginal = original
        recordingRevision = original ? .off : revisionMode
        recordingTone = replyTone
        recordingWindow = nil
        let id = activeRequest
        origin = nil; originIssue = ""
        choice = LanguageCatalog.target(targets.voice)
        mayUseAccount = defaults.bool(forKey:"accountFallback")
        // Bind the destination to the gesture before microphone/device startup can delay it.
        do { origin = try DraftDestination.capture(expectedPID: startPID) }
        catch {
            originIssue = error.localizedDescription
            let reason = (error as? DraftDestination.DeliveryError)?.rawValue ?? "unknown"
            log.notice("Could not capture destination: \(reason, privacy: .public)")
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != startPID {
            origin = nil; originIssue = "錄音期間已切換 App。"
        }
        if recordingRevision != .off { recordingWindow = origin?.speechWindow }
        do {
            try speech.begin(locale:recordingLocale) { [weak self] error in
                Task { @MainActor in self?.speechFailed(error, request:id) }
            }
            phase = .recording
            log.notice("Recording began")
            activity = "錄音中"; refreshStatus()
            recordingLimit = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(HoldSpeech.maximumDuration * 1_000_000_000)) } catch { return }
                if let self, self.activeRequest == id, self.phase == .recording { self.released() }
            }
        } catch { speechFailed(error, request:id) }
    }

    private func speechFailed(_ error: Error, request id: UUID) {
        guard activeRequest == id else { return }
        // Once released, end() owns the outstanding recognition result.
        if phase == .working { return }
        activeRequest = UUID(); recordingLimit?.cancel(); speech.cancel()
        origin = nil; phase = .idle
        reportRecognitionIssue(error)
    }

    private func cancelRecording() {
        guard phase == .recording else { return }
        activeRequest = UUID(); recordingLimit?.cancel(); speech.cancel()
        log.notice("Recording interrupted before release")
        origin = nil; phase = .idle; activity = "錄音已取消"; refreshStatus()
    }

    private func reportRecognitionIssue(_ error: Error) {
        log.notice("Recognition ended without a usable result")
        hint.stringValue = error.localizedDescription
        recordingIssue = error.localizedDescription
        activity = (error as? HoldSpeech.NoWords)?.title ?? "錄音未完成"
        refreshStatus()
    }

    private func released() {
        guard phase == .recording else { return }
        phase = .working; recordingLimit?.cancel(); recordingLimit = nil
        log.notice("Recording ended for transcription")
        let id = activeRequest, target = choice, dest = origin, issue = originIssue, allow = mayUseAccount
        let sourceLocale = recordingLocale, mode = recordingRevision, window = recordingWindow, original = recordingOriginal
        let tone = recordingTone
        let previous = mode == .off ? nil : recentSpeech.previous(in: window)
        origin = nil
        activity = "翻譯中"; refreshStatus()
        job = Task { [weak self] in
            guard let self else { return }
            var transcript = ""
            do {
                transcript = try await speech.end()
                try Task.checkCancellation()
                log.notice("Speech recognized")
                let output = original ? SpeechRevision.Output(text: transcript, usedPlainFallback: false) :
                    try await SpeechRevision.render(transcript, target: target, spoken: sourceLocale,
                        previous: previous, mode: mode, allowOrdinaryAccount: allow, tone: tone)
                let translated = output.text
                if output.usedPlainFallback { deliveryNote = "今次語境修正未能使用，已採用普通翻譯。" }
                try Task.checkCancellation()
                guard id == activeRequest else { return }
                guard let dest else {
                    saveForRecovery(source:"",result:translated,choice:nil,note:issue,id:id); return
                }
                do {
                    let receipt = try await dest.deliverInPlace(translated)
                    if mode != .off { recentSpeech.remember(transcript, in: window) }
                    switch receipt {
                    case .verified: log.notice("Translated draft verified")
                    case .pasted: log.notice("Translated text supplied for Paste")
                    case .typed: log.notice("Translated text dispatched to editor")
                    }
                    // Some editors accept Paste without exposing the inserted string.
                    // Keep a quiet in-memory backup without opening a window.
                    pendingSource = ""; pendingChoice = nil; pendingRevision = nil
                    savedResult = receipt == .verified ? "" : translated
                    recoveryText.string = savedResult
                    recoveryNote.stringValue = "上次譯文"
                    retryButton.isHidden = true
                }
                catch {
                    let reason = (error as? DraftDestination.DeliveryError)?.rawValue ?? "unknown"
                    log.notice("Could not complete insertion: \(reason, privacy: .public)")
                    saveForRecovery(source:"",result:translated,choice:nil,note:error.localizedDescription,id:id); return
                }
                guard id == activeRequest else { return }
                finish()
            } catch {
                guard id == activeRequest, !Task.isCancelled else { return }
                if transcript.isEmpty { finish(); reportRecognitionIssue(error) }
                else {
                    let retry = mode == .off ? nil : TranslationInput(text: transcript, target: target.name,
                        spokenLocale: sourceLocale.identifier, previousUtterance: previous, tone: tone)
                    saveForRecovery(source: transcript, result: "", choice: target, note: error.localizedDescription,
                                    id: id, revision: retry)
                }
            }
        }
    }
    private func finish() {
        activeRequest = UUID(); job = nil; phase = .idle; origin = nil; activity = ""
        refreshStatus()
    }
    private func saveForRecovery(source: String, result: String, choice: LanguageChoice?, note: String, id: UUID, revision: TranslationInput? = nil) {
        guard activeRequest == id else { return }
        if result.isEmpty { log.notice("Transcript available for translation retry") }
        else { log.notice("Translation available for manual copy") }
        pendingSource = source; savedResult = result; pendingChoice = choice; pendingRevision = revision
        retryButton.title = revision == nil ? "用 Codex 帳戶翻譯今次" : "用 Codex 修正今句及語境"
        recoveryText.string = result.isEmpty ? source : result
        recoveryNote.stringValue = note + (result.isEmpty ? "" : " 你可以複製譯文。")
        retryButton.isHidden = source.isEmpty
        finish()
        activity = result.isEmpty ? "待處理" : "譯文可複製"
        refreshStatus()
        // Keep the user's editor focused. The menu exposes the recoverable result.
    }

    private func window(_ title: String, width: CGFloat, height: CGFloat) -> NSWindow {
        let value = NSWindow(contentRect:NSRect(x:0,y:0,width:width,height:height),
            styleMask:[.titled,.closable],backing:.buffered,defer:false)
        value.title = title; value.isReleasedWhenClosed = false; value.center()
        return value
    }
    private func label(_ text: String, bold: Bool = false) -> NSTextField {
        let value = NSTextField(wrappingLabelWithString:text)
        value.font = bold ? .boldSystemFont(ofSize:14) : .systemFont(ofSize:13)
        return value
    }
    private func layout(_ win: NSWindow, _ views: [NSView]) {
        guard let parent = win.contentView else { return }
        let stack = NSStackView(views:views); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false; parent.addSubview(stack)
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo:parent.topAnchor,constant:18),
            stack.leadingAnchor.constraint(equalTo:parent.leadingAnchor,constant:20),
            stack.trailingAnchor.constraint(equalTo:parent.trailingAnchor,constant:-20)])
        for view in views where view is NSTextField || view is NSScrollView {
            view.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true
        }
    }
    private func buildSettings() {
        preferences = window(RelayUI.text("More settings…").trimmingCharacters(in: CharacterSet(charactersIn: "…")),width:650,height:600)
        for mode in RevisionMode.allCases {
            let title: String
            switch mode {
            case .off: title = "Standard translation"
            case .local: title = "Context and grammar · on device"
            case .localThenAccount: title = "Context and grammar · on device first, then Codex"
            }
            revisionInput.addItem(withTitle: RelayUI.text(title))
            revisionInput.lastItem?.representedObject = mode.rawValue
        }
        for tone in ReplyTone.allCases {
            toneInput.addItem(withTitle: RelayUI.text(tone.title))
            toneInput.lastItem?.representedObject = tone.rawValue
        }
        let toneTitle = RelayUI.text("Reply tone")
        toneInput.setAccessibilityLabel(toneTitle)
        toneInput.setAccessibilityIdentifier("reply-tone")
        toneRow.addArrangedSubview(label(toneTitle))
        toneRow.addArrangedSubview(toneInput)
        revisionInput.setAccessibilityLabel("聽寫譯文處理方式")
        revisionInput.toolTip = "語境修正會參考同一個視窗最近五分鐘內，你上一句成功輸入嘅聽寫。"
        revisionInput.target = self; revisionInput.action = #selector(revisionSelectionChanged)
        let locales = HoldSpeech.availableLocales.sorted { $0.identifier < $1.identifier }
        for loc in locales {
            let name = localeNames.localizedString(forIdentifier:loc.identifier) ?? loc.identifier
            spokenInput.addItem(withTitle:"\(name)（\(loc.identifier)）")
            spokenInput.lastItem?.representedObject = loc.identifier
        }
        hint.font = .systemFont(ofSize:12)
        screenSourceInput.addItem(withTitle: RelayUI.text("Detect automatically")); screenSourceInput.lastItem?.representedObject = ""
        for code in ["en", "zh-Hant", "zh-Hans", "ja", "ko", "fr", "de", "es", "da", "it", "pt", "ru", "ar", "hi"] {
            screenSourceInput.addItem(withTitle: localeNames.localizedString(forIdentifier: code) ?? code)
            screenSourceInput.lastItem?.representedObject = code
        }
        screenSourceInput.setAccessibilityLabel("畫面原文語言")
        let screenSettings = NSStackView(views: [label(RelayUI.text("Screen source language")), screenSourceInput])
        let speechSettings = NSStackView(views: [label(RelayUI.text("I speak")), spokenInput])
        let actions = NSStackView(views: [
            NSButton(title:RelayUI.text("Save"),target:self,action:#selector(saveSettings)),
            NSButton(title:RelayUI.text("Keyboard shortcuts") + "…",target:self,action:#selector(showShortcuts)),
            NSButton(title:RelayUI.text("Select screen region…"),target:self,action:#selector(selectFromSettings))])
        let languages = NSStackView(views: [screenTarget, voiceTarget])
        languages.orientation = .horizontal; languages.alignment = .top
        languages.distribution = .fillEqually; languages.spacing = 18
        layout(preferences,[languages, label(RelayUI.text("Screen translation"),bold:true),
            screenKeys, screenSettings,
            label(RelayUI.text("Dictation"),bold:true),speechKeys,
            speechSettings,revisionInput,toneRow,allowAccount,actions,hint])
        if let content = preferences.contentView {
            languages.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -40).isActive = true
        }
    }
    @objc private func showShortcuts() {
        guard phase == .idle else { return }
        shortcutWindow.show(keys.bindings) { [weak self] next in
            guard let self else { return [] }
            let failed = self.keys.apply(next)
            guard failed.isEmpty else { return failed }
            next.save(self.defaults)
            self.refreshStatus()
            return []
        }
    }
    @objc private func selectFromSettings() {
        guard saveChoices() else { return }
        preferences.orderOut(nil); startLiveScreen()
    }
    @objc private func showLanguages() {
        preferences.orderOut(nil)
        welcome.show(targets)
    }

    private func acceptLanguages(_ next: TranslationTargets) {
        let previous = targets
        next.save(to: defaults)
        if defaults.string(forKey: "speechLocale") == nil { defaults.set(systemSpeech, forKey: "speechLocale") }
        defaults.set(true, forKey: "languagesChosen")
        if next.voice != previous.voice { recentSpeech = RecentSpeech() }
        if next.screen != previous.screen { liveScreen.targetChanged() }
        configureMonitors()
        if !hasSpeechPermission || waitingForPrivacy { enableTranslation() }
        refreshStatus()
    }
    @objc private func showSettings() {
        let saved = targets
        screenTarget.reset(to: saved.screen)
        voiceTarget.reset(to: saved.voice)
        let source = defaults.string(forKey: "screenSourceLanguage") ?? ""
        screenSourceInput.selectItem(at: max(0, screenSourceInput.indexOfItem(withRepresentedObject: source)))
        revisionInput.selectItem(at: revisionInput.indexOfItem(withRepresentedObject: revisionMode.rawValue))
        toneInput.selectItem(at: toneInput.indexOfItem(withRepresentedObject: replyTone.rawValue))
        revisionSelectionChanged()
        let localeID = spokenLocale.identifier.replacingOccurrences(of:"_",with:"-").lowercased()
        let index = spokenInput.itemArray.firstIndex {
            ($0.representedObject as? String)?.replacingOccurrences(of:"_",with:"-").lowercased() == localeID
        }
        if let index { spokenInput.selectItem(at:index) }
        allowAccount.state = defaults.bool(forKey:"accountFallback") ? .on : .off
        NSApp.activate(ignoringOtherApps:true); preferences.makeKeyAndOrderFront(nil)
        preferences.makeFirstResponder(voiceTarget.search)
    }
    @objc private func revisionSelectionChanged() {
        let revising = revisionInput.selectedItem?.representedObject as? String != RevisionMode.off.rawValue
        allowAccount.isHidden = revising
        toneRow.isHidden = !revising
    }
    @objc private func saveSettings() {
        guard saveChoices() else { return }
        enableTranslation()
    }
    private func saveChoices() -> Bool {
        let next = TranslationTargets(screen: screenTarget.valueForSaving, voice: voiceTarget.valueForSaving)
        let previous = targets
        guard next.isValid else { hint.stringValue = RelayUI.text("Choose a reading language and a reply language."); return false }
        if let selected = revisionInput.selectedItem?.representedObject as? String, let mode = RevisionMode(rawValue: selected) {
            if mode != revisionMode || next.voice != previous.voice || spokenInput.selectedItem?.representedObject as? String != defaults.string(forKey: "speechLocale") {
                recentSpeech = RecentSpeech()
            }
            defaults.set(mode.rawValue, forKey: "speechRevisionMode")
        }
        if let value = toneInput.selectedItem?.representedObject as? String, let tone = ReplyTone(rawValue: value) {
            defaults.set(tone.rawValue, forKey: "replyTone")
        }
        next.save(to: defaults)
        if let locale = spokenInput.selectedItem?.representedObject as? String { defaults.set(locale,forKey:"speechLocale") }
        defaults.set(allowAccount.state == .on,forKey:"accountFallback")
        let source = screenSourceInput.selectedItem?.representedObject as? String ?? ""
        let changedSource = source != (defaults.string(forKey: "screenSourceLanguage") ?? "")
        defaults.set(source, forKey: "screenSourceLanguage")
        if changedSource || next.screen != previous.screen { liveScreen.targetChanged(force: changedSource) }
        refreshStatus()
        return true
    }

    private func buildRecovery() {
        recovery = window("上次聽寫",width:500,height:285)
        recoveryNote.font = .systemFont(ofSize:13)
        recoveryText.isEditable = false; recoveryText.isRichText = false
        recoveryText.font = .systemFont(ofSize:15); recoveryText.autoresizingMask = [.width]
        recoveryText.frame = NSRect(x:0,y:0,width:450,height:100); recoveryText.isVerticallyResizable = true
        recoveryText.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView(); scroll.borderType = .bezelBorder; scroll.hasVerticalScroller = true
        scroll.documentView = recoveryText; scroll.heightAnchor.constraint(equalToConstant:100).isActive = true
        retryButton.title = "用 Codex 帳戶翻譯今次"; retryButton.target = self
        retryButton.action = #selector(retryAccount); retryButton.bezelStyle = .rounded
        let row = NSStackView(views:[retryButton,NSButton(title:"複製",target:self,action:#selector(copyResult))])
        layout(recovery,[recoveryNote,scroll,row])
    }
    @objc private func showRecovery() {
        NSApp.activate(ignoringOtherApps:true); recovery.makeKeyAndOrderFront(nil)
    }
    @objc private func copyResult() {
        let value = savedResult.isEmpty ? pendingSource : savedResult
        guard phase == .idle, !value.isEmpty else { return }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(value, forType: .string) else { return }
        pendingSource = ""; savedResult = ""; pendingChoice = nil; pendingRevision = nil; recoveryText.string = ""
        recovery.orderOut(nil); activity = ""; refreshStatus()
    }
    @objc private func retryAccount() {
        guard phase == .idle, !pendingSource.isEmpty, let choice = pendingChoice else { return }
        let text = pendingSource, revision = pendingRevision
        phase = .working; activeRequest = UUID(); let id = activeRequest
        retryButton.isEnabled = false; activity = "翻譯中"; refreshStatus()
        job = Task { [weak self] in
            guard let self else { return }
            defer { retryButton.isEnabled = true }
            do {
                let output: String
                if let revision { output = try await AccountTranslation.revise(revision) }
                else { output = try await AccountTranslation.translate(text,target:choice.name) }
                try Task.checkCancellation()
                saveForRecovery(source:"",result:output,choice:nil,note:"",id:id)
            } catch { saveForRecovery(source:text,result:"",choice:choice,note:error.localizedDescription,id:id,revision:revision) }
        }
    }
}

@main
enum RelayMain {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--translate-stdio" {
            struct Request: Decodable { let text: String; let target: String?; let source: String? }
            Task { @MainActor in
                do {
                    let data = FileHandle.standardInput.readData(ofLength: 150001)
                    guard data.count <= 150000 else { throw CocoaError(.fileReadTooLarge) }
                    let request = try JSONDecoder().decode(Request.self, from: data)
                    guard !request.text.isEmpty, request.text.count <= 32000 else { throw CocoaError(.validationMissingMandatoryProperty) }
                    let name = request.target ?? TranslationTargets(defaults: .standard).screen
                    let target = LanguageCatalog.target(name)
                    let source = request.source.map { Locale(identifier: $0) } ?? DraftTranslation.screenSource(request.text)
                    let answer = try await DraftTranslation.local(request.text, to: target, screenSource: source)
                    FileHandle.standardOutput.write(try JSONEncoder().encode(["translation":answer]))
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data(error.localizedDescription.utf8)); exit(1)
                }
            }
            RunLoop.main.run()
            return
        }
        let app = NSApplication.shared
        let delegate = Relay()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
