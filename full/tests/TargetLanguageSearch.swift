import AppKit

// Compile alongside TargetLanguagePicker.swift and TranslationEngine.swift.
@main
struct TargetLanguageSearchTest {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            FileHandle.standardError.write(Data(("FAIL: " + message + "\n").utf8))
            exit(1)
        }
    }

    @MainActor static func main() {
        let suite = "relay.language-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for (system, expected) in [("en-GB","en"), ("fr-CA","fr"), ("ja-JP","ja"), ("de-DE","de"),
                                   ("zh-Hant-TW","zh-Hant"), ("zh-Hans-CN","zh-Hans"), ("yue-HK","yue-HK")] {
            let fresh = TranslationTargets(defaults: defaults, locale: Locale(identifier: system))
            expect(fresh == TranslationTargets(screen: expected, voice: expected), "Fresh preferences for " + system)
        }
        let offered = ["en-US","fr-FR","ja-JP","zh-HK","zh-CN"].map { Locale(identifier: $0) }
        expect(RelayUI.spokenIdentifier(preferred: ["fr-CA"], available: offered) == "fr-FR", "Compatible system dictation locale")
        expect(RelayUI.spokenIdentifier(preferred: ["yue-HK"], available: offered) == "zh-HK", "Cantonese recognizer")
        defaults.set("Dansk", forKey: "targetLanguage")
        expect(TranslationTargets(defaults: defaults) == TranslationTargets(screen: "Dansk", voice: "Dansk"), "Upgrade keeps both old targets")
        TranslationTargets(screen: "粵語（香港）", voice: "日本語（日文）").save(to: defaults)
        var split = TranslationTargets(defaults: defaults)
        expect(LanguageCatalog.target(split.screen).code == "yue-HK" && LanguageCatalog.target(split.voice).code == "ja", "Independent destinations")
        split.voice = "Español"; split.save(to: defaults)
        expect(TranslationTargets(defaults: defaults).screen == "粵語（香港）", "Changing draft language preserves screen target")
        split.screen = "dansk"; split.save(to: defaults)
        expect(TranslationTargets(defaults: defaults).voice == "Español", "Changing screen language preserves draft target")
        for (code, queries) in [
            ("da", ["丹麥", "丹麦", "丹麥語", "丹麥文 [da]", "Danish", "dansk", "DA"]),
            ("ja", ["日文", "日語", "Japanese", "日本語", "ja"]),
            ("es", ["espanol", "Español"]), ("fr", ["FRANCAIS"]),
            ("yue-HK", ["廣東話", "Cantonese"]), ("zh-Hant", ["繁體中文", "zh_Hant"]),
            ("zh-Hans", ["普通話", "简体中文"])
        ] {
            for query in queries {
                expect(LanguageCatalog.matches(query).first?.code == code, "First match for " + query)
            }
        }
        for label in ["丹麥文 [da]", "DANISH", "Dansk", "da"] {
            expect(LanguageCatalog.target(label).code == "da", "Saved Danish label " + label)
        }
        expect(LanguageCatalog.target("日本語（日文）").code == "ja", "Existing Japanese label")
        let catalog = LanguageCatalog.matches("")
        let codes = Set(catalog.map(\.code))
        let systemCodes = Set(Locale.LanguageCode.isoLanguageCodes.map(\.identifier))
        expect(systemCodes.isSubset(of: codes) && codes.count == catalog.count, "All system codes are browsable once")
        expect(LanguageCatalog.matches("   ").count == catalog.count, "Whitespace restores the whole catalog")
        expect(LanguageCatalog.matches("a").count > 8, "All matches, including those beyond the first page")
        print("Catalog contains \(catalog.count) targets")
        expect(LanguageCatalog.target("danis").code == nil, "A saved custom name must not be reinterpreted as a prefix")

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 220),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let picker = TargetLanguagePicker()
        window.contentView = picker
        window.layoutIfNeeded()
        let search = picker.search
        let scroll = picker.arrangedSubviews.compactMap { $0 as? NSScrollView }.first!
        let table = scroll.documentView as! NSTableView
        let current = "丹麥文 [da]"
        picker.reset(to: current)
        window.contentView?.layoutSubtreeIfNeeded()
        expect(picker.valueForSaving == current && table.numberOfRows == catalog.count, "Open with selection and full list")
        expect(!scroll.isHidden && scroll.hasVerticalScroller && !scroll.autohidesScrollers && scroll.scrollerStyle == .legacy,
               "Always-visible native scrollbar")
        expect(scroll.contentSize.height > 0 && table.rect(ofRow: table.numberOfRows - 1).maxY > scroll.contentSize.height,
               "List extends past its viewport")
        table.scrollRowToVisible(table.numberOfRows - 1)
        expect(NSLocationInRange(table.numberOfRows - 1, table.rows(in: scroll.documentVisibleRect)),
               "Scrollbar can reach the final language")
        expect(picker.valueForSaving == current, "Scrolling alone preserves the target")
        func type(_ text: String) -> NSTextView {
            _ = window.makeFirstResponder(search)
            guard let editor = search.currentEditor() as? NSTextView else { fatalError("Missing native field editor") }
            editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
            return editor
        }
        let editor = type("日文")
        expect(table.numberOfRows > 0 && table.numberOfRows < catalog.count, "Typing in the native search field filters results")
        expect(LanguageCatalog.target(picker.valueForSaving).code == "ja", "Save reads the filtered choice")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        expect(search.stringValue.isEmpty && table.numberOfRows == catalog.count, "Return selects and restores full browsing")
        expect(picker.valueForSaving == "日本語（日文）", "Return commits Japanese")
        _ = type("dan")
        expect(table.numberOfRows > 1, "Partial names offer matches and a custom choice")
        editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
        expect(table.selectedRow == 1, "Arrow keys traverse search results")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        expect(table.numberOfRows == catalog.count && picker.valueForSaving == "日本語（日文）", "Cancel restores chosen language")

        _ = type("自訂地區語體")
        expect(table.numberOfRows == 1 && picker.valueForSaving == "自訂地區語體", "Custom language remains available")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        expect(picker.valueForSaving == "自訂地區語體" && table.numberOfRows == catalog.count + 1, "Custom name persists after Return")
        _ = type("Danish")
        editor.setMarkedText("da", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        expect(!picker.control(search, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))),
               "Chinese input method retains Return while composing")
        editor.unmarkText()
        _ = type("")
        expect(table.numberOfRows == catalog.count + 1 && picker.valueForSaving == "自訂地區語體", "Clearing the query leaves the selection intact")
        picker.reset(to: current)
        expect(picker.valueForSaving == current && table.numberOfRows == catalog.count, "Reopen the saved target")
        picker.reset(to: "Danish")
        expect(picker.valueForSaving == "Danish", "Existing typed alias stays intact when simply browsing")
        _ = type("Japan")
        let rect = table.rect(ofRow: 0)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        func mouse(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        app.postEvent(mouse(.leftMouseUp), atStart: true)
        table.mouseDown(with: mouse(.leftMouseDown))
        expect(picker.valueForSaving == "日本語（日文）" && search.stringValue.isEmpty, "Single mouse click selects")
        print("PASS full list and scrollbar, native typing, filtered matches, mouse and keyboard selection, custom names, clearing and IME")
    }
}
