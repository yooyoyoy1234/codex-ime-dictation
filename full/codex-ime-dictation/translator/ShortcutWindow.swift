import AppKit

extension RelayBindings {
    static func title(_ mask: UInt64) -> String {
        modifiers.filter { mask & $0.bit != 0 }.map { RelayUI.text($0.side) + " " + $0.symbol }.joined(separator: " + ")
    }
    func title(for row: Int) -> String {
        guard let code = mainKeys?[row], let key = SystemChord.choices.first(where: { $0.0 == code }) else {
            return Self.title(masks[row])
        }
        let ordered = Self.modifiers.prefix(4).filter { masks[row] & $0.bit != 0 }.map(\.symbol)
        return (ordered + [key.1]).joined(separator: " ")
    }
    var screenTitle: String {
        [2, 3].map(title(for:)).filter { !$0.isEmpty }.joined(separator: "   /   ")
    }
}

@MainActor
final class ShortcutWindow: NSObject {
    private let panel = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private var rows: [[NSSegmentedControl]] = []
    private var popups: [NSPopUpButton] = []
    private var previous: [UInt64] = []
    private var standard: [Bool] = []
    private let warning = NSTextField(wrappingLabelWithString: "")
    private let save = NSButton()
    private var apply: ((RelayBindings) -> [Int])?
    private let names = ["Extra dictation · hold", "Translate voice · hold", "Screen · tap", "Screen alternative · tap"]

    override init() {
        super.init()
        panel.title = RelayUI.text("Keyboard shortcuts")
        panel.isReleasedWhenClosed = false
        let caption = NSTextField(wrappingLabelWithString: RelayUI.text("Choose two side-specific modifiers, or add a key. Letters and numbers require Control or Command. With a key, either side works. F1–F12 can be used alone."))
        let note = NSTextField(wrappingLabelWithString: RelayUI.text("Right Option stays with native dictation. Extra dictation uses Apple Speech."))
        note.textColor = .secondaryLabelColor
        let headers = ["", "Left", "Right", "Key", ""].map { title -> NSView in
            let label = NSTextField(labelWithString: title.isEmpty ? "" : RelayUI.text(title))
            label.font = .boldSystemFont(ofSize: 12)
            label.alignment = .center
            return label
        }
        var gridRows = [headers]
        for (row, title) in names.enumerated() {
            let label = NSTextField(labelWithString: RelayUI.text(title))
            let controls = [0, 4].map { offset -> NSSegmentedControl in
                let keys = RelayBindings.modifiers[offset..<(offset + 4)]
                let control = NSSegmentedControl(labels: keys.map(\.symbol), trackingMode: .selectAny,
                                                 target: self, action: #selector(modifierChanged(_:)))
                control.segmentStyle = .rounded
                control.font = .systemFont(ofSize: 15)
                control.setAccessibilityLabel(label.stringValue + " " + RelayUI.text(keys.first!.side))
                for i in 0..<4 {
                    control.setWidth(35, forSegment: i)
                    control.setToolTip(["Control", "Option", "Command", "Shift"][i], forSegment: i)
                }
                return control
            }
            rows.append(controls)
            let popup = NSPopUpButton()
            popup.addItem(withTitle: "—")
            for (key, name) in SystemChord.choices {
                if name == "0" || name == "F1" { popup.menu?.addItem(.separator()) }
                popup.addItem(withTitle: name)
                popup.lastItem?.representedObject = key
            }
            popup.selectItem(at: 0)
            popup.setAccessibilityLabel(label.stringValue + " " + RelayUI.text("Key"))
            popup.tag = row
            popup.target = self
            popup.action = #selector(keyChanged(_:))
            popups.append(popup)
            previous.append(0)
            standard.append(false)
            let clear = NSButton(image: NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: RelayUI.text("Clear"))!,
                                 target: self, action: #selector(clearRow(_:)))
            clear.isBordered = false
            clear.tag = row
            clear.toolTip = RelayUI.text("Clear") + " · " + label.stringValue
            gridRows.append([label, controls[0], controls[1], popup, clear])
        }
        let grid = NSGridView(views: gridRows)
        grid.columnSpacing = 16
        grid.rowSpacing = 12
        grid.yPlacement = .center
        grid.column(at: 1).xPlacement = .center
        grid.column(at: 2).xPlacement = .center
        warning.textColor = .systemRed
        warning.font = .systemFont(ofSize: 12)
        warning.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
        save.title = RelayUI.text("Save")
        save.target = self
        save.action = #selector(commit)
        save.bezelStyle = .rounded
        save.keyEquivalent = "\r"
        let cancel = NSButton(title: RelayUI.text("Cancel"), target: self, action: #selector(close))
        cancel.keyEquivalent = "\u{1b}"
        let reset = NSButton(title: RelayUI.text("Restore defaults"), target: self, action: #selector(restore))
        let actions = NSStackView(views: [reset, NSView(), cancel, save])
        let stack = NSStackView(views: [caption, grid, note, warning, actions])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        let width = max(540, grid.fittingSize.width)
        for view in [caption, note, warning, actions] as [NSView] {
            view.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        panel.center()
    }

    func show(_ current: RelayBindings, apply: @escaping (RelayBindings) -> [Int]) {
        self.apply = apply
        if !panel.isVisible { display(current) }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func mask(_ row: Int) -> UInt64 {
        RelayBindings.modifiers.enumerated().reduce(UInt64(0)) { result, entry in
            let index = entry.offset
            return result | (rows[row][index / 4].isSelected(forSegment: index % 4) ? entry.element.bit : 0)
        }
    }

    private func setMask(_ mask: UInt64, row: Int) {
        for (index, key) in RelayBindings.modifiers.enumerated() {
            let bits = standard[row] ? SystemChord.groups[index % 4].0 : key.bit
            rows[row][index / 4].setSelected(mask & bits != 0, forSegment: index % 4)
        }
    }

    private func display(_ values: RelayBindings) {
        for i in rows.indices {
            let code = values.mainKeys?[i]
            standard[i] = code != nil
            previous[i] = standard[i] ? 0 : values.masks[i]
            if let code { popups[i].selectItem(at: popups[i].indexOfItem(withRepresentedObject: code)) }
            else { popups[i].selectItem(at: 0) }
            setMask(values.masks[i], row: i)
        }
        validateSelection()
    }

    @objc private func keyChanged(_ sender: NSPopUpButton) {
        let i = sender.tag
        let enabled = sender.selectedItem?.representedObject != nil
        if enabled != standard[i] {
            if enabled { previous[i] = mask(i) }
            standard[i] = enabled
            setMask(previous[i], row: i)
        }
        validateSelection()
    }

    @objc private func modifierChanged(_ sender: NSSegmentedControl) {
        for i in rows.indices where standard[i] {
            guard let side = rows[i].firstIndex(of: sender) else { continue }
            for index in 0..<4 {
                rows[i][1-side].setSelected(sender.isSelected(forSegment: index), forSegment: index)
            }
        }
        validateSelection()
    }

    @objc private func clearRow(_ sender: NSButton) {
        let i = sender.tag
        popups[i].selectItem(at: 0)
        standard[i] = false
        previous[i] = 0
        setMask(0, row: i)
        validateSelection()
    }

    private var selection: RelayBindings {
        var main: [Int: UInt32] = [:]
        var values = rows.indices.map(mask)
        for i in rows.indices {
            if let code = popups[i].selectedItem?.representedObject as? UInt32 {
                main[i] = code
                values[i] &= 0x2b  // canonical left-side bits for either-side modifiers
            }
        }
        return RelayBindings(original: values[0], speech: values[1], screen: values[2], external: values[3],
                             mainKeys: main.isEmpty ? nil : main)
    }

    @objc private func validateSelection() {
        let issue = selection.issue
        save.isEnabled = issue == nil
        switch issue {
        case .reserved: warning.stringValue = RelayUI.text("Reserved shortcut. Choose another combination.")
        case .unsafeKey: warning.stringValue = RelayUI.text("Add Control or Command to a letter or number.")
        case .invalid: warning.stringValue = RelayUI.text("Choose two keys or clear the row. Right Option alone is reserved.")
        case .conflict: warning.stringValue = RelayUI.text("Two shortcuts overlap. Change one or clear its row.")
        case nil: warning.stringValue = ""
        }
    }
    @objc private func restore() { display(RelayBindings()) }
    @objc private func close() { panel.orderOut(nil) }
    @objc private func commit() {
        let next = selection
        guard next.issue == nil else { return }
        guard let failed = apply?(next) else { return }
        if !failed.isEmpty {
            warning.stringValue = RelayUI.text("Shortcut unavailable. Choose another combination.") + " " +
                failed.map { next.title(for: $0) }.joined(separator: ", ")
            return
        }
        close()
    }
}
