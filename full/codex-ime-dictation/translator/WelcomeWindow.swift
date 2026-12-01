import AppKit

@MainActor
final class WelcomeWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let read = TargetLanguagePicker(title: RelayUI.text("Read in"), identifier: "welcome-read")
    private let reply = TargetLanguagePicker(title: RelayUI.text("Reply in"), identifier: "welcome-reply")
    private let sentence = NSTextField(string: RelayUI.text("Where is the station?"))
    private let result = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private var preview: Task<Void, Never>?
    private var attempt = UUID()
    private let saved: (TranslationTargets) -> Void

    init(saved: @escaping (TranslationTargets) -> Void) {
        self.saved = saved
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 340),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = RelayUI.text("Translation languages")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        let choices = NSStackView(views: [read, reply])
        choices.distribution = .fillEqually
        choices.alignment = .top
        choices.spacing = 18
        sentence.setAccessibilityLabel(RelayUI.text("Try a sentence"))
        sentence.setAccessibilityIdentifier("welcome-sentence")
        sentence.lineBreakMode = .byTruncatingTail
        let tryButton = NSButton(title: RelayUI.text("Try a sentence"), target: self, action: #selector(trySentence))
        let saveButton = NSButton(title: RelayUI.text("Save"), target: self, action: #selector(save))
        saveButton.setAccessibilityIdentifier("welcome-save")
        saveButton.keyEquivalent = "\r"
        result.font = .systemFont(ofSize: 14)
        result.isSelectable = true
        result.maximumNumberOfLines = 2
        result.setAccessibilityIdentifier("welcome-result")
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        let sample = NSStackView(views: [sentence, tryButton])
        let actions = NSStackView(views: [progress, result, saveButton])
        result.setContentHuggingPriority(.defaultLow, for: .horizontal)
        result.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sentence.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let line = NSBox(); line.boxType = .separator
        let content = window.contentView!
        let stack = NSStackView(views: [choices, line, sample, actions])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -12)
        ] + [choices, line, sample, actions].map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
    }

    func show(_ current: TranslationTargets) {
        resetPreview()
        read.reset(to: current.screen); reply.reset(to: current.voice)
        sentence.stringValue = RelayUI.text("Where is the station?")
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(read.search)
    }

    private func resetPreview() {
        attempt = UUID(); preview?.cancel(); preview = nil
        result.stringValue = ""; progress.stopAnimation(nil)
    }

    @objc private func trySentence() {
        resetPreview()
        let input = sentence.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { window.makeFirstResponder(sentence); return }
        let target = LanguageCatalog.target(reply.valueForSaving)
        let exampleLocale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let locale = input == RelayUI.text("Where is the station?") ? exampleLocale : DraftTranslation.screenSource(input)
        let id = attempt
        progress.startAnimation(nil)
        preview = Task { [weak self] in
            let value: String
            do { value = try await DraftTranslation.local(input, to: target, screenSource: locale) }
            catch { value = RelayUI.text("This preview needs a supported, installed language pair.") }
            guard let self, !Task.isCancelled, self.attempt == id else { return }
            self.progress.stopAnimation(nil)
            if self.reply.valueForSaving == target.name && self.sentence.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) == input {
                self.result.stringValue = value
            }
        }
    }

    @objc private func save() {
        let next = TranslationTargets(screen: read.valueForSaving, voice: reply.valueForSaving)
        guard next.isValid else { NSSound.beep(); return }
        resetPreview(); window.orderOut(nil); saved(next)
    }

    func windowWillClose(_ notification: Notification) { resetPreview() }
}
