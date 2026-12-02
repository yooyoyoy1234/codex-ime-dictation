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
    // Samples are sRGB, in image order (top left first).
    let corners: [UInt32]
    var clearWidthOnRight: CGFloat = 0

    var ink: UInt32?
    private static let linearChannel: [Double] = (0...255).map {
        let v = Double($0) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    private static func luminance(_ rgb: UInt32) -> Double {
        0.2126 * linearChannel[Int(rgb >> 16)] + 0.7152 * linearChannel[Int((rgb >> 8) & 255)] + 0.0722 * linearChannel[Int(rgb & 255)]
    }
    var darkInk: Bool {
        let values = corners.map(Self.luminance)
        return (values.min()! + 0.05) / 0.05 >= 1.05 / (values.max()! + 0.05)
    }
    var foreground: NSColor {
        guard let ink else { return darkInk ? .black : .white }
        return NSColor(srgbRed: CGFloat(ink >> 16)/255, green: CGFloat((ink >> 8) & 255)/255, blue: CGFloat(ink & 255)/255, alpha: 1)
    }

    fileprivate static func distance(_ a: UInt32, _ b: UInt32) -> Int {
        max(abs(Int(a >> 16) - Int(b >> 16)),
            abs(Int((a >> 8) & 255) - Int((b >> 8) & 255)),
            abs(Int(a & 255) - Int(b & 255)))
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
        guard let bytes = CVPixelBufferGetBaseAddress(pixel)?.assumingMemoryBound(to: UInt8.self) else { return rows }
        let w = CVPixelBufferGetWidth(pixel), h = CVPixelBufferGetHeight(pixel), stride = CVPixelBufferGetBytesPerRow(pixel)
        func color(_ x: Int, _ y: Int) -> UInt32 {
            let i = min(h - 1, max(0, y)) * stride + min(w - 1, max(0, x)) * 4
            return UInt32(bytes[i+2]) << 16 | UInt32(bytes[i+1]) << 8 | UInt32(bytes[i])
        }
        return rows.map { row in
            let box = CGRect(x: row.box.minX * CGFloat(w), y: (1 - row.box.maxY) * CGFloat(h),
                             width: row.box.width * CGFloat(w), height: row.box.height * CGFloat(h))
            // The modal colour inside each quarter samples the actual bubble. A median
            // of separate channels can invent a colour in dense antialiased CJK text.
            var palette = [UInt32: Int]()
            func sample(_ xHalf: Int, _ yHalf: Int) -> UInt32 {
                var counts = [UInt32: Int]()
                var best = 0, background: UInt32 = 0
                for y in 0..<6 {
                    for x in 0..<10 {
                        let u = CGFloat(xHalf) * 0.5 + (CGFloat(x) + 0.5) / 20
                        let v = CGFloat(yHalf) * 0.5 + (CGFloat(y) + 0.5) / 12
                        let rgb = color(Int(box.minX + u * box.width), Int(box.minY + v * box.height))
                        let key = rgb & 0xFCFCFC
                        palette[rgb, default: 0] += 1
                        counts[key, default: 0] += 1
                        if counts[key]! > best { best = counts[key]!; background = rgb }
                    }
                }
                return background
            }
            var surface = CaptionSurface(corners: [sample(0, 0), sample(1, 0), sample(0, 1), sample(1, 1)])
            let shades = surface.corners.map(luminance)
            // Match the host's ink when enough text pixels agree and it remains
            // legible against every sampled background. Otherwise use black or white.
            surface.ink = palette.filter { rgb, count in
                guard count >= 3 else { return false }
                let ink = luminance(rgb)
                return shades.allSatisfy { (max(ink, $0) + 0.05) / (min(ink, $0) + 0.05) >= 4.5 }
            }.max { a,b in a.value == b.value ? a.key < b.key : a.value < b.value }?.key
            // A short form label may expand into verified empty space, up to the
            // first border, glyph or bubble corner. Erasure never expands with it.
            let start = max(0, Int(ceil(box.maxX)))
            let end = min(w, start + Int(min(160, box.height * 4)))
            if start < end {
                var x = start
                while x < end {
                    let clear = [0.08, 0.50, 0.92].allSatisfy { v in
                        let rgb = color(x, Int(box.minY + v * box.height))
                        return distance(rgb, surface.corners[v < 0.5 ? 1 : 3]) < 18
                    }
                    if !clear { break }
                    x += 1
                }
                surface.clearWidthOnRight = max(0, CGFloat(x - start) - box.height * 0.32) / CGFloat(w)
            }
            var line = row
            line.bands = [CaptionBand(box: row.box, surface: surface)]
            return line
        }
    }
}

struct CaptionBand: Equatable, Sendable {
    let box: CGRect
    let surface: CaptionSurface?
}

struct ScreenLine: Equatable, Sendable {
    var text: String
    let box: CGRect
    var lineHeight: CGFloat? = nil
    var rowCount: Int = 1
    var bands: [CaptionBand] = []
    var marker = ""

    var sourceBands: [CaptionBand] { bands.isEmpty ? [CaptionBand(box: box, surface: nil)] : bands }
    var displayText: String { marker.isEmpty ? text : marker + " " + text }

    private static let cjk = CharacterSet(charactersIn: "\u{3000}"..."\u{30ff}").union(CharacterSet(charactersIn: "\u{3400}"..."\u{9fff}"))
    private static let listStart = try! NSRegularExpression(pattern: #"^(?:[•●▪◦‣]|[-*–](?=\s)|[0-9０-９]{1,3}[.)、](?![0-9０-９])|[（(][0-9０-９]{1,3}[）)])\s*"#)

    static func paragraphs(_ rows: [ScreenLine]) -> [ScreenLine] {
        var groups = [ScreenLine]()
        var last: ScreenLine?
        for var row in rows {
            if let prefix = listStart.firstMatch(in: row.text, range: NSRange(row.text.startIndex..., in: row.text)),
               let range = Range(prefix.range, in: row.text), range.upperBound != row.text.endIndex {
                row.marker = row.text[range].trimmingCharacters(in: .whitespaces)
                row.text = String(row.text[range.upperBound...])
            }
            defer { last = row }
            guard let previous = last, let group = groups.last else { groups.append(row); continue }
            let h = max(previous.box.height, row.box.height)
            let gap = previous.box.minY - row.box.maxY
            let advance = previous.box.width / CGFloat(max(1, previous.text.count))
            let indent = row.box.minX - group.box.minX
            let aligned = abs(indent) <= 0.012 || (!group.marker.isEmpty && indent >= 0 && indent < advance * 3)
            let left = min(row.box.minX, previous.box.minX), right = max(row.box.maxX, previous.box.maxX)
            let touchesColumn = rows.contains { other in
                guard other.box != row.box && other.box != previous.box,
                      other.box.midY > row.box.minY && other.box.midY < previous.box.maxY else { return false }
                return other.box.minX < right + advance * 2 && other.box.maxX > left - advance * 2
            }
            let surfacesMatch: Bool
            if let upper = previous.bands.last?.surface, let lower = row.bands.first?.surface {
                surfacesMatch = CaptionSurface.distance(upper.corners[2], lower.corners[0]) < 30
            } else { surfacesMatch = true }
            guard row.marker.isEmpty, previous.text.count >= 12, previous.box.width >= 0.23, aligned,
                  min(previous.box.height,row.box.height) >= h * 0.72, gap >= -0.12*h, gap <= 0.78*h,
                  surfacesMatch, !touchesColumn, group.rowCount < 12 else { groups.append(row); continue }
            let tight = group.text.unicodeScalars.last.map(cjk.contains) == true && row.text.unicodeScalars.first.map(cjk.contains) == true
            groups[groups.count-1] = ScreenLine(text: group.text + (tight ? "" : " ") + row.text,
                box: group.box.union(row.box), lineHeight: group.lineHeight ?? previous.box.height,
                rowCount: group.rowCount + 1, bands: group.sourceBands + row.sourceBands, marker: group.marker)
        }
        return groups
    }
}

/// Only paint behind the original lines. The space between them and the area
/// into which the translation wraps remain transparent to the real app.
private final class CaptionCanvas: NSView {
    var bands: [CaptionBand] = [] { didSet { needsDisplay = true } }
    func physical(_ b: CGRect) -> CGRect {
        CGRect(x: b.minX*bounds.width, y: b.minY*bounds.height, width: b.width*bounds.width, height: b.height*bounds.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        for band in bands {
            let rect = physical(band.box)
            guard rect.intersects(dirtyRect) else { continue }
            if let surface = band.surface, let image = surface.image() {
                context.interpolationQuality = .high
                context.draw(image, in: rect)
            } else { NSColor.windowBackgroundColor.setFill(); rect.fill() }
        }
    }
}

@MainActor
final class RegionCaptions {
    let panel: NSPanel
    private let canvas: CaptionCanvas
    private var previous = [ScreenLine]()
    private var previousObstacles = [CGRect]()
    init(region: ScreenRegion) {
        panel = NSPanel(contentRect: region.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(region.frame, display: false)
        panel.title = "原位畫面譯文"; panel.isOpaque = false; panel.backgroundColor = .clear
        panel.hasShadow = false; panel.ignoresMouseEvents = true; panel.isReleasedWhenClosed = false
        panel.level = .statusBar; panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        canvas = CaptionCanvas(frame: NSRect(origin: .zero, size: region.frame.size))
        canvas.setAccessibilityElement(false)
        panel.contentView = canvas
        panel.orderFrontRegardless()
    }

    func display(_ translations: [ScreenLine], obstacles: [CGRect] = []) {
        guard translations != previous || obstacles != previousObstacles else { return }
        previous = translations; previousObstacles = obstacles
        let bounds = canvas.bounds
        let occupied = (obstacles.isEmpty ? translations.map(\.box) : obstacles).map(canvas.physical)
        canvas.bands = translations.flatMap(\.sourceBands)
        var renderedCount = 0
        for line in translations {
            let source = canvas.physical(line.box)
            let right = occupied.filter { $0.minX >= source.maxX && $0.minY < source.maxY && $0.maxY > source.minY }
                                .map(\.minX).min() ?? bounds.maxX
            let extra = line.rowCount == 1 ? (line.bands.first?.surface?.clearWidthOnRight ?? 0) * bounds.width : 0
            let width = min(right - source.minX, source.width + extra)
            let rect = CGRect(x: source.minX, y: source.minY, width: max(1, width), height: source.height).intersection(bounds)
            guard !rect.isEmpty else { continue }
            let label: NSTextField
            if renderedCount < canvas.subviews.count, let field = canvas.subviews[renderedCount] as? NSTextField { label = field }
            else {
                label = NSTextField(wrappingLabelWithString: "")
                label.isBezeled = false; label.drawsBackground = false
                label.setAccessibilityIdentifier("onscreen-translation")
                canvas.addSubview(label)
            }
            let content = line.displayText
            label.setAccessibilityLabel(content)
            label.maximumNumberOfLines = line.rowCount
            label.lineBreakMode = line.rowCount == 1 ? .byTruncatingTail : .byWordWrapping
            label.cell?.truncatesLastVisibleLine = true
            let color: NSColor = line.bands.first?.surface?.foreground ?? .labelColor
            let rowHeight = (line.lineHeight ?? line.box.height) * bounds.height
            let size = min(32, max(11, (rowHeight * 0.83).rounded()))
            let minimum = min(size, max(11, ceil(size * 0.85)))
            let style = NSMutableParagraphStyle()
            style.alignment = .natural
            var pointSize = size
            while true {
                let font = NSFont.systemFont(ofSize: pointSize)
                style.headIndent = line.marker.isEmpty ? 0 : ((line.marker + " ") as NSString).size(withAttributes: [.font:font]).width
                let value = NSAttributedString(string: content, attributes: [.font:font, .foregroundColor:color, .paragraphStyle:style])
                label.attributedStringValue = value
                let measure = CGSize(width: max(1, rect.width - 4), height: CGFloat.greatestFiniteMagnitude)
                let measured = value.boundingRect(with: measure, options: [.usesLineFragmentOrigin, .usesFontLeading])
                let fits = measured.height <= rect.height + 1 && measured.width <= measure.width + 1
                if fits || pointSize <= minimum { break }
                pointSize -= 1
            }
            label.frame = rect
            renderedCount += 1
        }
        for extra in canvas.subviews.dropFirst(renderedCount) { extra.removeFromSuperview() }
    }
    func close() { panel.orderOut(nil); panel.close() }
}
