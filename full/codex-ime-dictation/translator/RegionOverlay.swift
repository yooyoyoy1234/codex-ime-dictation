import AppKit
import CoreVideo

struct ScreenRegion {
    let display: CGDirectDisplayID
    let displayFrame: CGRect
    let frame: CGRect
    let scale: CGFloat

    // AppKit places the origin at the bottom left. ScreenCaptureKit measures
    // sourceRect from the top left of the selected display, in points.
    var sourceRect: CGRect {
        CGRect(x: frame.minX - displayFrame.minX, y: displayFrame.maxY - frame.maxY,
               width: frame.width, height: frame.height)
    }
    init?(screen: NSScreen, frame: NSRect) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let clipped = frame.standardized.intersection(screen.frame)
        guard !clipped.isNull, clipped.width >= 12, clipped.height >= 10 else { return nil }
        display = number.uint32Value; displayFrame = screen.frame; self.frame = clipped; scale = screen.backingScaleFactor
    }
}

@MainActor
private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
private final class RegionSelectionView: NSView {
    let completed: (CGRect?) -> Void
    private var anchor: NSPoint?
    private var selection = NSRect.zero
    init(frame: NSRect, completed: @escaping (CGRect?) -> Void) {
        self.completed = completed
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError("Use init(frame:completed:)") }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { completed(nil) } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { completed(nil) }
    override func mouseDown(with event: NSEvent) { anchor = convert(event.locationInWindow, from: nil); mouseDragged(with: event) }
    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let p = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(anchor.x,p.x), y: min(anchor.y,p.y), width: abs(anchor.x-p.x), height: abs(anchor.y-p.y)).intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        guard let window, selection.width >= 12, selection.height >= 10 else { completed(nil); return }
        completed(window.convertToScreen(convert(selection, to: nil)))
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.22).setFill()
        let shade = NSBezierPath(rect: bounds)
        if !selection.isEmpty { shade.appendRect(selection) }
        shade.windingRule = .evenOdd; shade.fill()
        if !selection.isEmpty {
            NSColor.white.setStroke()
            let edge = NSBezierPath(rect: selection.insetBy(dx: 1, dy: 1))
            edge.lineWidth = 2; edge.stroke()
        } else {
            let text = "拖曳選擇持續翻譯範圍　·　Esc 取消" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 16, weight: .medium),
                                                      .foregroundColor: NSColor.white, .backgroundColor: NSColor.black.withAlphaComponent(0.75)]
            let size = text.size(withAttributes: attrs)
            text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY), withAttributes: attrs)
        }
    }
}

@MainActor
final class RegionPicker {
    private var panels = [NSPanel]()
    private var previous: NSRunningApplication?
    func show(_ completion: @escaping (ScreenRegion?) -> Void) {
        close()
        previous = NSWorkspace.shared.frontmostApplication
        let screens = NSScreen.screens
        guard !screens.isEmpty else { completion(nil); return }
        let mouse = NSEvent.mouseLocation
        var key: NSPanel?
        for screen in screens {
            let p = SelectionPanel(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            p.title = "圈選持續翻譯範圍"; p.setFrame(screen.frame, display: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
            p.level = .screenSaver; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let v = RegionSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size)) { [weak self] rect in
                guard let self, !panels.isEmpty else { return }
                let region = rect.flatMap { ScreenRegion(screen: screen, frame: $0) }
                close(); completion(region)
            }
            p.contentView = v; p.makeFirstResponder(v)
            panels.append(p); p.orderFrontRegardless()
            if screen.frame.contains(mouse) { key = p }
        }
        NSApp.activate(ignoringOtherApps: true)
        (key ?? panels.first)?.makeKeyAndOrderFront(nil)
    }
    func close() {
        guard !panels.isEmpty else { return }
        for panel in panels { panel.orderOut(nil); panel.close() }
        panels.removeAll()
        if NSApp.isActive, let previous, previous.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previous.activate(options: [])
        }
        previous = nil
    }
}

struct CaptionSurface: Equatable, Sendable {
    // Four background samples in image order, top left to bottom right.
    let corners: [UInt32]
    var darkInk: Bool {
        let luminance = corners.map { rgb -> Double in
            func linear(_ shift: UInt32) -> Double {
                let v = Double((rgb >> shift) & 255) / 255
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
        }
        return (luminance.min()! + 0.05) / 0.05 >= 1.05 / (luminance.max()! + 0.05)
    }

    func image() -> CGImage? {
        let pixels = corners.flatMap { [UInt8(($0 >> 16) & 255), UInt8(($0 >> 8) & 255), UInt8($0 & 255), UInt8(255)] }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func apply(to rows: [ScreenLine], in pixel: CVPixelBuffer) -> [ScreenLine] {
        guard CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else { return rows }
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(pixel)?.assumingMemoryBound(to: UInt8.self) else { return rows }
        let w = CVPixelBufferGetWidth(pixel), h = CVPixelBufferGetHeight(pixel), stride = CVPixelBufferGetBytesPerRow(pixel)
        return rows.map { row in
            var line = row
            let box = CGRect(x: row.box.minX * CGFloat(w), y: (1 - row.box.maxY) * CGFloat(h),
                             width: row.box.width * CGFloat(w), height: row.box.height * CGFloat(h))
            func background(right: Bool, bottom: Bool) -> UInt32 {
                var channels = [[UInt8]](repeating: [], count: 3)
                for j in 0..<5 {
                    // Include bare pixels at the edge as well as gaps between strokes.
                    let v = (bottom ? 0.60 : -0.10) + CGFloat(j) * 0.125
                    let y = min(h - 1, max(0, Int(box.minY + box.height * v)))
                    for i in 0..<9 {
                        let u = (right ? 0.49 : 0.01) + CGFloat(i) * 0.061
                        let x = min(w - 1, max(0, Int(box.minX + box.width * u)))
                        let offset = y * stride + x * 4
                        for channel in 0..<3 { channels[channel].append(data[offset + 2 - channel]) }
                    }
                }
                let m = channels.map { UInt32($0.sorted()[$0.count / 2]) }
                return m[0] << 16 | m[1] << 8 | m[2]
            }
            line.surface = CaptionSurface(corners: [background(right: false, bottom: false), background(right: true, bottom: false),
                                                      background(right: false, bottom: true), background(right: true, bottom: true)])
            return line
        }
    }
}

struct ScreenLine: Equatable, Sendable {
    let text: String
    let box: CGRect
    var lineHeight: CGFloat? = nil
    var rowCount: Int = 1
    var surface: CaptionSurface? = nil

    static func paragraphs(_ rows: [ScreenLine]) -> [ScreenLine] {
        var groups = [ScreenLine]()
        var last: ScreenLine?
        for row in rows {
            defer { last = row }
            guard let previous = last, let group = groups.last else { groups.append(row); continue }
            let h = max(previous.box.height, row.box.height)
            let gap = previous.box.minY - row.box.maxY
            let aligned = abs(previous.box.minX - row.box.minX) < 0.025
            let touchesColumn = rows.contains { other in
                other != row && other != previous &&
                (row.box.minY < other.box.midY && other.box.midY < row.box.maxY ||
                 previous.box.minY < other.box.midY && other.box.midY < previous.box.maxY)
            }
            guard previous.text.count >= 18, previous.box.width >= 0.38, aligned,
                  min(previous.box.height,row.box.height) >= h * 0.72, gap >= -0.12*h, gap <= 0.86*h,
                  !touchesColumn, group.rowCount < 9 else { groups.append(row); continue }
            groups[groups.count-1] = ScreenLine(text: group.text + " " + row.text,
                box: group.box.union(row.box), lineHeight: group.lineHeight ?? previous.box.height,
                rowCount: group.rowCount + 1)
        }
        return groups
    }
}

private final class CaptionField: NSTextField {
    var surface: CaptionSurface? {
        didSet {
            guard oldValue != surface else { return }
            backgroundImage = surface?.image()
            textColor = surface.map { $0.darkInk ? .black : .white } ?? .labelColor
            needsDisplay = true
        }
    }
    private var backgroundImage: CGImage?
    override func draw(_ dirtyRect: NSRect) {
        if let image = backgroundImage, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            if isFlipped { context.translateBy(x: 0, y: bounds.height); context.scaleBy(x: 1, y: -1) }
            context.interpolationQuality = .high
            context.draw(image, in: bounds)
            context.restoreGState()
        } else { NSColor.windowBackgroundColor.setFill(); bounds.fill() }
        super.draw(dirtyRect)
    }
}

@MainActor
final class RegionCaptions {
    let panel: NSPanel
    private let canvas: NSView
    private var previous = [ScreenLine]()
    private var previousObstacles = [CGRect]()
    init(region: ScreenRegion) {
        panel = NSPanel(contentRect: region.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(region.frame, display: false)
        panel.title = "原位畫面譯文"; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.hasShadow = false; panel.ignoresMouseEvents = true; panel.isReleasedWhenClosed = false
        panel.level = .statusBar; panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        canvas = NSView(frame: NSRect(origin: .zero, size: region.frame.size))
        canvas.setAccessibilityElement(false)
        panel.contentView = canvas
        panel.orderFrontRegardless()
    }

    func display(_ translations: [ScreenLine], obstacles: [CGRect] = []) {
        guard translations != previous || obstacles != previousObstacles else { return }
        previous = translations; previousObstacles = obstacles
        let bounds = canvas.bounds
        func physical(_ b: CGRect) -> CGRect {
            CGRect(x: b.minX*bounds.width, y: b.minY*bounds.height, width: b.width*bounds.width, height: b.height*bounds.height)
        }
        let occupied = (obstacles.isEmpty ? translations.map(\.box) : obstacles).map(physical)
        var renderedCount = 0
        for line in translations {
            let source = physical(line.box)
            let label: CaptionField
            if renderedCount < canvas.subviews.count, let existing = canvas.subviews[renderedCount] as? CaptionField { label = existing }
            else { label = CaptionField(wrappingLabelWithString: ""); label.drawsBackground = false; label.setAccessibilityIdentifier("onscreen-translation") }
            label.stringValue = line.text
            label.setAccessibilityLabel(line.text)
            label.surface = line.surface
            let rowHeight = (line.lineHeight ?? line.box.height)*bounds.height
            let size = min(32, max(12, (rowHeight*0.83).rounded()))
            label.font = .systemFont(ofSize:size, weight:.regular)
            let right = occupied.filter { $0.minX > source.maxX && $0.minY < source.maxY && $0.maxY > source.minY }
                                .map(\.minX).min() ?? bounds.maxX
            let left = max(0, source.minX - 2)
            let natural = ceil((line.text as NSString).size(withAttributes:[.font:label.font!]).width) + 8
            let width = max(1, min(right-left-1, max(source.width+5, min(source.width+max(30,source.width*0.22), natural))))
            let rect = NSRect(x:left, y:source.minY-2, width:width, height:max(source.height+4,size+3)).intersection(bounds)
            guard !rect.isEmpty else { continue }
            label.maximumNumberOfLines = line.rowCount
            label.lineBreakMode = line.rowCount == 1 ? .byTruncatingTail : .byWordWrapping
            label.cell?.truncatesLastVisibleLine = true
            label.frame = rect
            if label.superview == nil { canvas.addSubview(label) }
            renderedCount += 1
        }
        for extra in canvas.subviews.dropFirst(renderedCount) { extra.removeFromSuperview() }
    }
    func close() { panel.orderOut(nil); panel.close() }
}
