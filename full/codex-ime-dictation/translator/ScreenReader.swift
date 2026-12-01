import AppKit
import Vision
import VisionKit
import CoreText

/// All input is supplied by the selected-region capture. Live Text runs on device.
final class ScreenReader {
    // Older Intel Macs may not offer Live Text. Prepare the accurate reader
    // during setup using a generated image, without sampling the screen.
    private static let warmup: Task<Void, Never>? = {
        guard !ImageAnalyzer.isSupported else { return nil }
        return Task.detached(priority: .utility) {
            guard let context = CGContext(data: nil, width: 240, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                  let request = try? ScreenText.recognitionRequest() else { return }
            context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 240, height: 60))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: CTFontCreateWithName("Helvetica" as CFString, 28, nil), .foregroundColor: CGColor(gray: 0, alpha: 1)
            ]
            context.textPosition = CGPoint(x: 8, y: 15)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Station", attributes: attributes)), context)
            if let image = context.makeImage() { try? VNImageRequestHandler(cgImage: image).perform([request]) }
        }
    }()

    static func prepare() { _ = warmup }

    private let analyzer = ImageAnalyzer.isSupported ? ImageAnalyzer() : nil
    private let configuration: ImageAnalyzer.Configuration
    private let source: Locale?
    private var fallback: VNRecognizeTextRequest?

    init(source: Locale? = nil) {
        self.source = source
        var config = ImageAnalyzer.Configuration(.text)
        if let source, analyzer != nil,
           let match = ScreenText.recognitionLocale(source, in: ImageAnalyzer.supportedTextRecognitionLanguages) {
            config.locales = [match]
        }
        configuration = config
    }

    private func accurate() throws -> VNRecognizeTextRequest {
        if let fallback { return fallback }
        let request = try ScreenText.recognitionRequest(source: source)
        fallback = request
        return request
    }

    func text(in data: Data) async throws -> String {
        try Task.checkCancellation()
        if let analyzer, let file = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateImageAtIndex(file, 0, nil),
           let result = try? await analyzer.analyze(image, orientation: .up, configuration: configuration) {
            try Task.checkCancellation()
            let text = result.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        await Self.warmup?.value
        try Task.checkCancellation()
        let rows = try ScreenText.lines(VNImageRequestHandler(data: data), request: accurate())
        try Task.checkCancellation()
        guard !rows.isEmpty else { throw ScreenText.Failure.noText }
        return rows.map(\.text).joined(separator: "\n")
    }

    func lines(in pixel: CVPixelBuffer) async throws -> [ScreenLine] {
        try Task.checkCancellation()
        if let analyzer, let analysis = try? await analyzer.analyze(pixel, orientation: .up, configuration: configuration) {
            try Task.checkCancellation()
            if analysis.hasResults(for: .text) {
                let size = CGSize(width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel))
                if let rows = await LiveTextPositions.shared.lines(in: analysis, size: size) { return rows }
            } else {
                let detector = VNDetectTextRectanglesRequest()
                try VNImageRequestHandler(cvPixelBuffer: pixel).perform([detector])
                if detector.results?.isEmpty != false { return [] }
            }
        }
        await Self.warmup?.value
        try Task.checkCancellation()
        return try ScreenText.lines(VNImageRequestHandler(cvPixelBuffer: pixel), request: accurate())
    }
}

/// Read text and its geometry from the same native analysis. The AppKit view is
/// private to this process and never shown. It does not inspect other apps.
@MainActor
private final class LiveTextPositions {
    static let shared = LiveTextPositions()
    private let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    private let image = NSImageView()
    private let overlay = ImageAnalysisOverlayView()

    private init() {
        window.isReleasedWhenClosed = false
        window.contentView = image
        image.imageScaling = .scaleAxesIndependently
        image.addSubview(overlay)
        overlay.trackingImageView = image
        overlay.preferredInteractionTypes = .textSelection
        overlay.isSupplementaryInterfaceHidden = true
    }

    func lines(in analysis: ImageAnalysis, size: CGSize) -> [ScreenLine]? {
        if image.image?.size != size {
            window.setContentSize(size)
            image.frame = CGRect(origin: .zero, size: size)
            image.image = NSImage(size: size)
            overlay.frame = image.bounds
        }
        overlay.analysis = analysis
        overlay.setContentsRectNeedsUpdate()
        image.layoutSubtreeIfNeeded()
        defer { overlay.analysis = nil }

        func normalizedBox(_ screen: CGRect) -> CGRect? {
            guard !screen.isEmpty, !screen.isInfinite else { return nil }
            let rect = image.convert(window.convertFromScreen(screen), from: nil).intersection(image.bounds)
            guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { return nil }
            return CGRect(x: rect.minX / size.width, y: (image.isFlipped ? size.height - rect.maxY : rect.minY) / size.height,
                          width: rect.width / size.width, height: rect.height / size.height)
        }

        var rows = [ScreenLine]()
        func collect(_ element: NSAccessibilityProtocol, depth: Int) {
            let role = element.accessibilityRole()
            if role == .textArea || role == .staticText || role == .textField,
               let raw = element.accessibilityValue() as? String, !raw.isEmpty {
                let lines = raw.split(whereSeparator: \.isNewline)
                for part in lines {
                    let text = part.trimmingCharacters(in: .whitespaces)
                    guard !text.isEmpty else { continue }
                    let rect: NSRect
                    if lines.count == 1 { rect = element.accessibilityFrame() }
                    else {
                        guard let object = element as? NSObject,
                              object.responds(to: NSSelectorFromString("accessibilityFrameForRange:")) else { return }
                        rect = element.accessibilityFrame(for: NSRange(part.startIndex..<part.endIndex, in: raw))
                    }
                    if let box = normalizedBox(rect) { rows.append(ScreenLine(text: text, box: box)) }
                }
            } else if depth < 8 {
                for child in element.accessibilityChildren() ?? [] {
                    if let item = child as? NSAccessibilityProtocol { collect(item, depth: depth + 1) }
                }
            }
        }
        collect(overlay, depth: 0)
        // Different OS versions can expose a different accessibility tree.
        // Reject incomplete geometry instead of assigning text to another cell.
        func characters(_ s: String) -> [Character] {
            s.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }.sorted()
        }
        guard !rows.isEmpty, characters(rows.map(\.text).joined()) == characters(analysis.transcript) else { return nil }
        return rows
    }
}
