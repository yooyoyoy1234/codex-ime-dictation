import AppKit

/// A nonactivating caption attached to the selected message in WhatsApp.
@MainActor final class VoiceMessageBubble {
    struct Content: Equatable {
        let translation: String
        let transcript: String
        let status: String
        let actionTitle: String?
    }

    private let panel: NSPanel
    private let scroll = NSScrollView()
    private let words = NSTextView()
    private let originalButton = NSButton()
    private let actionButton = NSButton()
    private let closeButton = NSButton()
    private var displayed: Content?
    private var showingOriginal = false
    private var lastAnchor: NSRect?
    private var lastWindow: NSRect?
    private var lastSize: NSSize = .zero
    private var lastHeightLimit: CGFloat = 0
    var onAction: (() -> Void)?
    var onClose: (() -> Void)?

    init() {
        panel = NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title = RelayUI.text("Voice message translation")
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.isMovable = false
        panel.isExcludedFromWindowsMenu = true
        panel.collectionBehavior = [.transient,.fullScreenAuxiliary]
        let background = BubbleBackground(frame:.zero)
        panel.contentView = background
        words.drawsBackground = false
        words.isEditable = false
        words.isSelectable = true
        words.isRichText = false
        words.isVerticallyResizable = true
        words.isHorizontallyResizable = false
        words.autoresizingMask = [.width]
        words.textContainerInset = .zero
        words.textContainer?.lineFragmentPadding = 0
        words.textContainer?.widthTracksTextView = true
        words.font = .systemFont(ofSize:13)
        words.textColor = .labelColor
        words.setAccessibilityLabel(RelayUI.text("Translation"))
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = words
        background.addSubview(scroll)
        for button in [originalButton,actionButton] {
            button.isBordered = false
            button.font = .systemFont(ofSize:11,weight:.medium)
            button.contentTintColor = .linkColor
            button.target = self
            button.setButtonType(.momentaryChange)
            background.addSubview(button)
        }
        originalButton.action = #selector(toggleOriginal)
        actionButton.action = #selector(act)
        closeButton.image = NSImage(systemSymbolName:"xmark",accessibilityDescription:RelayUI.text("Close"))
        closeButton.imageScaling = .scaleProportionallyDown
        closeButton.isBordered = false
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.setAccessibilityLabel(RelayUI.text("Close"))
        closeButton.target = self
        closeButton.action = #selector(close)
        background.addSubview(closeButton)
    }

    func reset() {
        hide()
        displayed = nil
        showingOriginal = false
        lastAnchor = nil
        lastWindow = nil
        lastSize = .zero
        lastHeightLimit = 0
        words.string = ""
    }
    func hide() { if panel.isVisible { panel.orderOut(nil) } }
    func covers(_ point:CGPoint) -> Bool { panel.isVisible && panel.frame.contains(point) }

    func show(_ content:Content, at anchor:NSRect, within window:NSRect) {
        guard let screen = NSScreen.screens.first(where:{$0.frame.intersects(anchor)}) else { hide(); return }
        let area = window.intersection(screen.visibleFrame).insetBy(dx:3,dy:3)
        guard area.width >= 110, area.height >= 36 else { hide(); return }
        let hasResult = !content.translation.isEmpty
        let hasOriginal = !content.transcript.isEmpty
        let displayOriginal = showingOriginal && hasResult && hasOriginal
        // Show the source immediately while translating, then replace it with the reading language.
        let primary = hasResult ? content.translation : (hasOriginal ? content.transcript : content.status)
        var text = primary
        if displayOriginal { text += "\n\n" + RelayUI.text("Transcript") + "\n" + content.transcript }
        if hasOriginal && !hasResult && !content.status.isEmpty { text += "\n\n" + content.status }
        let width = min(area.width, min(390,max(200,anchor.width >= 100 ? anchor.width : 245)))
        let belowSpace = max(0,anchor.minY-area.minY+1)
        let aboveSpace = max(0,area.maxY-anchor.maxY+1)
        let heightLimit = min(240,area.height*0.48,max(belowSpace,aboveSpace))
        if displayed != content || words.string != text || lastSize.width != width || lastHeightLimit != heightLimit {
            words.string = text
            words.setAccessibilityLabel(RelayUI.text(hasResult ? "Translation" : hasOriginal ? "Transcript" : "Voice message translation"))
            originalButton.isHidden = !(hasResult && hasOriginal)
            originalButton.title = RelayUI.text(displayOriginal ? "Hide transcript" : "Transcript")
            actionButton.isHidden = content.actionTitle == nil
            actionButton.title = content.actionTitle ?? ""
            let hasActions = !originalButton.isHidden || !actionButton.isHidden
            let textWidth = width-39
            words.setFrameSize(NSSize(width:textWidth,height:max(18,words.frame.height)))
            words.textContainer?.containerSize = NSSize(width:textWidth,height:.greatestFiniteMagnitude)
            var h:CGFloat = 17
            if let manager = words.layoutManager, let container = words.textContainer {
                manager.ensureLayout(for:container)
                h = max(17,ceil(manager.usedRect(for:container).height)+1)
            }
            let footer:CGFloat = hasActions ? 22 : 0
            let bodyHeight = min(h,max(17,heightLimit-15-footer))
            let size = NSSize(width:width,height:bodyHeight+15+footer)
            panel.setContentSize(size)
            scroll.hasVerticalScroller = h>bodyHeight+1
            scroll.frame = NSRect(x:9,y:7+footer,width:textWidth,height:bodyHeight)
            words.frame = NSRect(x:0,y:0,width:textWidth,height:max(h,bodyHeight))
            scroll.contentView.scroll(to:.zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            closeButton.frame = NSRect(x:width-26,y:size.height-27,width:23,height:24)
            var x:CGFloat = 8
            for button in [originalButton,actionButton] where !button.isHidden {
                let w = min(width-12-x,ceil(button.fittingSize.width)+7)
                button.frame = NSRect(x:x,y:3,width:w,height:20)
                x += w+6
            }
            lastSize = size
            lastHeightLimit = heightLimit
            displayed = content
        }
        let left = anchor.midX >= window.midX ? anchor.maxX-lastSize.width : anchor.minX
        let x = min(max(area.minX,left),area.maxX-lastSize.width)
        let below = belowSpace >= lastSize.height || belowSpace >= aboveSpace
        let preferred = below ? anchor.minY-lastSize.height+1 : anchor.maxY-1
        let y = min(area.maxY-lastSize.height,max(area.minY,preferred))
        let origin = NSPoint(x:x,y:y)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        lastAnchor = anchor
        lastWindow = window
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    @objc private func toggleOriginal() {
        showingOriginal.toggle()
        if let content = displayed, let anchor = lastAnchor, let win = lastWindow { show(content,at:anchor,within:win) }
    }
    @objc private func act() { onAction?() }
    @objc private func close() { onClose?() }

    private final class BubbleBackground:NSView {
        override func draw(_ dirtyRect:NSRect) {
            let shape = NSBezierPath(roundedRect:bounds.insetBy(dx:0.5,dy:0.5),xRadius:9,yRadius:9)
            NSColor.controlBackgroundColor.setFill(); shape.fill()
            NSColor.separatorColor.setStroke(); shape.lineWidth = 0.7; shape.stroke()
        }
    }
}
