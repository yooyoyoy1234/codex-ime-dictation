import AppKit
import UniformTypeIdentifiers
import OSLog

@MainActor final class VoiceMessageWindow: NSObject, NSWindowDelegate {
    private enum Phase { case ready, exporting, recognizing, translating }
    private let target: () -> LanguageChoice
    private let changed: () -> Void
    private var phase = Phase.ready
    private var session = UUID()
    private var work: Task<Void,Never>?
    private let archive: VoiceMessageArchive
    private struct RecentFile {
        let item: AXUIElement
        let window: AXUIElement
        let sessionKey: String
        let receipt: VoiceDownloadReceipt
        let version: VoiceMessageDownload.FileIdentity
    }
    private var recentFile: RecentFile?
    private var input: URL?
    private var anchor: VoiceMessageAnchor?
    private var tracking: Timer?
    private var scrollMonitor: Any?
    private var frameGrace: TimeInterval = 0
    private lazy var bubble: VoiceMessageBubble = {
        let view = VoiceMessageBubble()
        view.onClose = { [weak self] in self?.cancel() }
        view.onAction = { [weak self] in self?.bubbleAction() }
        return view
    }()
    private var selectedTarget: LanguageChoice?
    private var automaticSince: Date?
    private var needsDownloads = false
    var retryAutomatic:((VoiceMessageAnchor)->Bool)?
    private let log = Logger(subsystem:"local.codexskills.dictationrelay",category:"ReceivedVoice")
    private struct SavedCaption {
        let anchor:VoiceMessageAnchor
        let content:VoiceMessageBubble.Content
        let view:VoiceMessageBubble
        let automatic:Bool
    }
    private var captions = [SavedCaption]()
    private var captionTimer: Timer?
    private var needsApple = false, needsAccount = false
    private var options = [(String,Locale)]()
    private var panel: NSPanel!
    private let spoken = NSComboBox(), hint = NSTextField(wrappingLabelWithString:"")
    private let sourceLabel = NSTextField(labelWithString:""), targetLabel = NSTextField(labelWithString:"")
    private let original = NSTextView(), translated = NSTextView()
    private let retry = NSButton(), cloud = NSButton(), copy = NSButton()
    var busy: Bool { phase != .ready }
    var hasResult: Bool { input != nil }
    init(target:@escaping () -> LanguageChoice, archive:VoiceMessageArchive = .init(), changed:@escaping () -> Void) {
        self.target = target; self.archive = archive; self.changed = changed; super.init()
    }

    private func prepare() {
        if panel != nil { return }
        panel = NSPanel(contentRect:NSRect(x:0,y:0,width:410,height:300),styleMask:[.titled,.closable,.resizable,.utilityWindow,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title = RelayUI.text("Voice message translation"); panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false; panel.isFloatingPanel = true; panel.delegate = self; panel.center()
        guard let view = panel.contentView else { return }
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(stack)
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo:view.topAnchor,constant:10),stack.bottomAnchor.constraint(equalTo:view.bottomAnchor,constant:-10),
            stack.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:12),stack.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-12)])
        func button(_ b:NSButton,_ title:String,_ action:Selector) { b.title = RelayUI.text(title); b.target = self; b.action = action; b.bezelStyle = .rounded; b.controlSize = .small }
        let name = NSTextField(labelWithString:RelayUI.text("Sender’s language"))
        name.font = .systemFont(ofSize:11)
        var locales = HoldSpeech.availableLocales
        if MultilingualVoice.installed != nil {
            for code in MultilingualVoice.common where !locales.contains(where: { $0.language.languageCode?.identifier == code }) {
                locales.append(Locale(identifier: code))
            }
        }
        options = locales.map { ((RelayUI.displayLocale.localizedString(forIdentifier:$0.identifier) ?? $0.identifier) + " · " + $0.identifier.replacingOccurrences(of:"_",with:"-"),$0) }
            .sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
        let auto = RelayUI.text("Automatic (on-device)")
        spoken.addItems(withObjectValues:[auto]+options.map(\.0)); spoken.completes = true; spoken.numberOfVisibleItems = 12
        spoken.controlSize = .small; spoken.setAccessibilityLabel(name.stringValue)
        spoken.stringValue = options.first(where:{$0.1.identifier == UserDefaults.standard.string(forKey:"receivedVoiceLocale")})?.0 ?? auto
        button(retry,"Transcribe again",#selector(again))
        let controls = NSStackView(views:[name,spoken,retry]); controls.spacing = 5
        stack.addArrangedSubview(controls); controls.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true
        spoken.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        hint.textColor = .secondaryLabelColor; hint.font = .systemFont(ofSize:12); hint.maximumNumberOfLines = 3
        stack.addArrangedSubview(hint); hint.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true
        func textBox(_ title:NSTextField,_ text:NSTextView) -> NSScrollView {
            title.font = .systemFont(ofSize:12,weight:.semibold); stack.addArrangedSubview(title)
            text.isEditable = false; text.isSelectable = true; text.isRichText = false; text.font = .systemFont(ofSize:14)
            text.isVerticallyResizable = true; text.isHorizontallyResizable = false; text.autoresizingMask = [.width]
            text.textContainer?.widthTracksTextView = true; text.textContainerInset = .init(width:5,height:3)
            let sc = NSScrollView(); sc.hasVerticalScroller = true; sc.autohidesScrollers = true; sc.borderType = .bezelBorder
            sc.documentView = text; stack.addArrangedSubview(sc); sc.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive = true
            sc.heightAnchor.constraint(greaterThanOrEqualToConstant:40).isActive = true; return sc
        }
        original.setAccessibilityLabel(RelayUI.text("Transcript")); translated.setAccessibilityLabel(RelayUI.text("Translation"))
        let first = textBox(sourceLabel,original), second = textBox(targetLabel,translated)
        first.heightAnchor.constraint(equalTo:second.heightAnchor).isActive = true
        button(copy,"Copy translation",#selector(copyText)); button(cloud,"Translate text with Codex",#selector(useService))
        stack.addArrangedSubview(NSStackView(views:[cloud,copy]))
        panel.minSize = NSSize(width:400,height:260)
    }

    private func begin(next:VoiceMessageAnchor? = nil) {
        if let a = anchor, let item = a.item, a.signature != nil, !translated.string.isEmpty,
           let next, next.item.map({!CFEqual($0,item)}) == true {
            let view = VoiceMessageBubble()
            let content = VoiceMessageBubble.Content(translation:translated.string,transcript:original.string,status:"",actionTitle:nil)
            view.onClose = { [weak self,weak view] in self?.captions.removeAll{$0.view === view}; view?.reset() }
            captions.append(.init(anchor:a,content:content,view:view,automatic:automaticSince != nil))
            if captions.count > 12 { captions.removeFirst().view.reset() }
            if captionTimer == nil {
                let timer = Timer(timeInterval:0.4,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.drawSavedCaptions() } }
                captionTimer = timer; RunLoop.main.add(timer,forMode:.common)
            }
        }
        if let item = next?.item {
            captions.removeAll { saved in
                guard let other = saved.anchor.item,CFEqual(item,other) else{return false}
                saved.view.reset(); return true
            }
        }
        clear(); prepare()
        let choice = target(); selectedTarget = choice
        sourceLabel.stringValue = RelayUI.text("Transcript")
        targetLabel.stringValue = RelayUI.text("Translation") + " · " + (LanguageCatalog.exact(choice.name)?.displayName ?? choice.name)
        original.string = ""; translated.string = ""
    }
    private func drawSavedCaptions() {
        for saved in captions {
            if phase != .exporting, let frame = saved.anchor.visibleFrame(),let win = saved.anchor.windowFrame { saved.view.show(saved.content,at:frame,within:win) }
            else { saved.view.hide() }
        }
        if captions.isEmpty { captionTimer?.invalidate(); captionTimer = nil }
    }
    func captionCovers(_ point:CGPoint) -> Bool {
        let cocoaPoint = VoiceAX.cocoa(CGRect(origin:point,size:.zero)).origin
        return bubble.covers(cocoaPoint) || captions.contains { $0.view.covers(cocoaPoint) }
    }
    func stopAutomatic() {
        if automaticSince != nil { cancel() }
        captions.removeAll { if $0.automatic { $0.view.reset(); return true }; return false }
    }
    func translate(_ note:VoiceMessageAnchor, newerThan since:Date? = nil) {
        guard !busy else { return }
        let selected = note.guardingConversation()
        let message = selected.archiveMessage()
        var current:VoiceDownloadReceipt?
        if let recentFile, let item = selected.item, selected.signature != nil, selected.sameWindow(), selected.sameMessage,
           CFEqual(item,recentFile.item), CFEqual(selected.window,recentFile.window), anchor?.sameWindow() == true,
           message.sessionKey == recentFile.sessionKey, VoiceMessageDownload.FileIdentity(recentFile.receipt.url) == recentFile.version {
            current = recentFile.receipt
        }
        begin(next:selected); panel.orderOut(nil); anchor = selected; automaticSince = since
        let id = session
        phase = .exporting; status("Getting the selected voice message…"); update()
        drawSavedCaptions()
        monitorNavigation()
        work = Task { [weak self] in
            guard let self else { return }
            do {
                guard message.contact.conversationOwner != nil else { throw VoiceMessageIssue("The WhatsApp conversation could not be identified.") }
                let archive = self.archive
                let receipt:VoiceDownloadReceipt
                if let current { receipt = current }
                else if let saved = try await Task.detached(priority:.userInitiated,operation:{ try archive.cached(message) }).value {
                    receipt = saved
                } else {
                    let temp = try VoiceMessageWorkspace()
                    defer { withExtendedLifetime(temp) {} }
                    let fresh = try await WhatsAppVoiceExport.export(selected,into:temp.folder)
                    try Task.checkCancellation(); guard session == id else { return }
                    if let since, fresh.messageDate < since { cancel(); return }
                    receipt = try await Task.detached(priority:.userInitiated,operation:{ try archive.store(fresh,for:message) }).value
                }
                try Task.checkCancellation(); guard session == id else { return }
                if let since, receipt.messageDate < since { cancel(); return }
                if let item = selected.item, let version = VoiceMessageDownload.FileIdentity(receipt.url) {
                    recentFile = RecentFile(item:item,window:selected.window,sessionKey:message.sessionKey,receipt:receipt,version:version)
                }
                input = receipt.url; trackMessage(); recognize(online:false)
            } catch {
                guard session == id, !Task.isCancelled else { return }
                let key = (error as? VoiceMessageIssue)?.key
                if since != nil, ["Click the voice message again while WhatsApp is in front.","WhatsApp did not offer Save to Downloads for this message."].contains(key ?? ""),
                   retryAutomatic?(selected) == true { cancel(); return }
                needsDownloads = key == "Allow access to Downloads to translate WhatsApp audio."
                phase = .ready; hint.stringValue = error.localizedDescription
                trackMessage()
                update()
            }
        }
    }
    func chooseFile() {
        guard !busy else { return }
        prepare()
        let picker = NSOpenPanel(); picker.canChooseDirectories = false; picker.allowsMultipleSelection = false
        picker.allowedContentTypes = [.audio]+["ogg","opus","oga","m4a","wav","caf","mp3","aiff"].compactMap { UTType(filenameExtension:$0) }
        NSApp.activate(ignoringOtherApps:true)
        picker.begin { [weak self] reply in if reply == .OK, let url = picker.url { self?.readFile(url) } }
    }
    func readFile(_ url:URL) {
        guard !busy else { return }
        begin(); input = url; panel.center(); panel.makeKeyAndOrderFront(nil); recognize(online:false)
    }
    func showLast() { prepare(); detach(); panel.center(); panel.makeKeyAndOrderFront(nil); update() }
    private func trackMessage() {
        guard anchor != nil else { return }
        // Allow the chat time to regain focus after its native message menu closes.
        frameGrace = ProcessInfo.processInfo.systemUptime + 1.8
        tracking?.invalidate()
        let t = Timer(timeInterval:0.25,repeats:true) { [weak self] _ in MainActor.assumeIsolated {
            self?.drawBubble()
        } }
        tracking = t; RunLoop.main.add(t,forMode:.common)
    }
    private func monitorNavigation() {
        // If WhatsApp exposes no bubble identity, a scroll or navigation invalidates the saved point.
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching:[.scrollWheel,.leftMouseDown,.keyDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let a = self.anchor, a.isFront else { return }
                    if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == WhatsAppVoiceExport.menuEventTag { return }
                    if a.signature != nil { return } // The timer validates the actual message while the user types.
                    if event.type != .scrollWheel || a.item == nil { self.detach() }
                }
            }
        }
    }
    private func drawBubble() {
        guard phase != .exporting, var a = anchor else { return }
        if ProcessInfo.processInfo.systemUptime <= frameGrace, a.visibleFrame() == nil, let restored = a.refreshed() {
            a = restored
            anchor = restored
        }
        guard let frame = a.visibleFrame(), let window = a.windowFrame else {
            bubble.hide()
            if ProcessInfo.processInfo.systemUptime > frameGrace { detach() }
            return
        }
        let action: String?
        if busy || !translated.string.isEmpty { action = nil }
        else if needsApple || needsAccount { action = cloud.title }
        else if needsDownloads { action = RelayUI.text("Allow Downloads access…") }
        else if input == nil { action = RelayUI.text("Try again") }
        else { action = RelayUI.text("Sender’s language") }
        let content = VoiceMessageBubble.Content(translation:translated.string,transcript:original.string,status:hint.stringValue,actionTitle:action)
        bubble.show(content,at:frame,within:window)
    }
    private func bubbleAction() {
        guard !busy else { return }
        if needsDownloads, let current = anchor { chooseDownloads(for:current) }
        else if needsApple || needsAccount { useService() }
        else if input == nil, let current = anchor { translate(current) }
        else { showLast() }
    }
    private func chooseDownloads(for current:VoiceMessageAnchor) {
        let picker = NSOpenPanel()
        let folder = FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask)[0]
        picker.directoryURL = folder; picker.canChooseFiles = false; picker.canChooseDirectories = true
        picker.prompt = RelayUI.text("Allow Downloads access…")
        picker.begin { [weak self] result in
            guard result == .OK, let url = picker.url, url.resolvingSymlinksInPath().standardizedFileURL == folder.resolvingSymlinksInPath().standardizedFileURL,
                  let self else { return }
            VoiceMessageDownload.remember(folder:url)
            current.app.activate(options:[.activateIgnoringOtherApps])
            Task { @MainActor in
                try? await Task.sleep(nanoseconds:200_000_000)
                if current.sameWindow(),current.sameMessage { self.translate(current) }
            }
        }
    }
    private func detach() {
        bubble.reset()
        anchor = nil; tracking?.invalidate(); tracking = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor); self.scrollMonitor = nil }
    }
    private func status(_ key:String) { hint.stringValue = RelayUI.text(key) }
    private func update() {
        if panel != nil {
            hint.isHidden = hint.stringValue.isEmpty; spoken.isEnabled = !busy
            retry.isEnabled = input != nil && !busy; copy.isEnabled = !translated.string.isEmpty
            cloud.isHidden = busy || (!needsApple && !needsAccount)
            cloud.title = RelayUI.text(needsApple ? "Use Apple online for this audio" : "Translate text with Codex")
        }
        drawBubble(); changed()
    }
    private func sourceSelection() throws -> Locale? {
        let value = spoken.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        if value == RelayUI.text("Automatic (on-device)") || value.isEmpty { UserDefaults.standard.removeObject(forKey:"receivedVoiceLocale"); return nil }
        let norm = value.replacingOccurrences(of:"_",with:"-").lowercased()
        let exact = options.first { $0.0 == value || $0.1.identifier.replacingOccurrences(of:"_",with:"-").lowercased() == norm }?.1
        let requested = LanguageCatalog.exact(value).map { Locale(identifier:$0.code == "yue-HK" ? "zh-HK" : $0.code) }
        guard let locale = exact ?? requested.flatMap({ l in options.first(where:{ $0.1.language.maximalIdentifier == l.language.maximalIdentifier })?.1 ?? options.first(where:{ $0.1.language.languageCode == l.language.languageCode })?.1 }) else {
            throw VoiceMessageIssue("Choose the sender’s language and transcribe again.")
        }
        UserDefaults.standard.set(locale.identifier,forKey:"receivedVoiceLocale")
        return locale
    }
    @objc private func again() {
        guard !busy else { return }
        selectedTarget = target()
        if let choice = selectedTarget { targetLabel.stringValue = RelayUI.text("Translation")+" · "+(LanguageCatalog.exact(choice.name)?.displayName ?? choice.name) }
        recognize(online:false)
    }
    private func recognize(online:Bool) {
        guard let url = input, let choice = selectedTarget else { return }
        let language: Locale?
        do { language = try sourceSelection() } catch { phase = .ready; hint.stringValue = error.localizedDescription; update(); return }
        let id = session
        needsApple = false; needsAccount = false; original.string = ""; translated.string = ""; sourceLabel.stringValue = RelayUI.text("Transcript")
        phase = .recognizing; status(language == nil ? "Identifying the spoken language…" : "Transcribing…"); update()
        work = Task { [weak self] in
            do {
                var localResult: (Locale, String)?
                if !online, let engine = MultilingualVoice.installed {
                    localResult = try? await engine.recognize(url, language: language)
                    try Task.checkCancellation()
                }
                let locale: Locale
                if let result = localResult { locale = result.0 }
                else if let language { locale = language }
                else { locale = try await VoiceMessageSpeech.detect(url) }
                try Task.checkCancellation(); guard let self, self.session == id else { return }
                self.sourceLabel.stringValue = RelayUI.text("Transcript")+" · "+(RelayUI.displayLocale.localizedString(forIdentifier:locale.identifier) ?? locale.identifier)
                self.status("Transcribing…"); self.update()
                let words: String
                if let result = localResult { words = result.1 }
                else { words = try await VoiceMessageSpeech.transcribe(url,locale:locale,allowAppleService:online) }
                try Task.checkCancellation(); guard self.session == id else { return }
                self.original.string = words; self.phase = .translating; self.status("Translating…"); self.update()
                do {
                    let answer = try await DraftTranslation.local(words,to:choice,spokenLocale:locale)
                    guard self.session == id, !Task.isCancelled else { return }
                    self.translated.string = answer; self.hint.stringValue = ""
                    if self.automaticSince != nil { self.log.notice("New voice translated on device") }
                } catch {
                    guard self.session == id, !Task.isCancelled else { return }
                    self.needsAccount = true; self.status("Local translation is unavailable. Codex can translate just the transcript.")
                }
                self.phase = .ready; self.update()
            } catch {
                guard let self, self.session == id, !Task.isCancelled else { return }
                self.needsApple = error is VoiceMessageSpeech.AppleServiceNeeded
                self.phase = .ready; self.hint.stringValue = error.localizedDescription; self.update()
            }
        }
    }
    @objc private func useService() {
        guard !busy else { return }
        if needsApple { recognize(online:true); return }
        guard needsAccount, let selectedTarget, !original.string.isEmpty else { return }
        let id = session, words = original.string
        phase = .translating; status("Translating…"); update()
        work = Task { [weak self] in
            do {
                let value = try await AccountTranslation.translate(words,target:selectedTarget.name)
                guard let self, self.session == id, !Task.isCancelled else { return }
                self.translated.string = value; self.needsAccount = false; self.hint.stringValue = ""; self.phase = .ready; self.update()
            } catch {
                guard let self, self.session == id, !Task.isCancelled else { return }
                self.hint.stringValue = error.localizedDescription; self.phase = .ready; self.update()
            }
        }
    }
    @objc private func copyText() { guard !translated.string.isEmpty else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(translated.string,forType:.string) }
    private func clear() { session = UUID(); work?.cancel(); work = nil; detach(); input = nil; phase = .ready; needsApple = false; needsAccount = false; needsDownloads = false; automaticSince = nil }
    func cancel() { clear(); original.string = ""; translated.string = ""; update() }
    func windowWillClose(_ notification: Notification) { cancel() }
}
