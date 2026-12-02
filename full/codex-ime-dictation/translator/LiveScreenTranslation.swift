import AppKit
import CoreMedia
import ScreenCaptureKit
import Vision
import OSLog

private enum RegionFrame: @unchecked Sendable {
    case pixels(CVPixelBuffer)
    case blank
}

private func samePixels(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Bool {
    let h = CVPixelBufferGetHeight(a), w = CVPixelBufferGetWidth(a)
    guard w == CVPixelBufferGetWidth(b), h == CVPixelBufferGetHeight(b),
          CVPixelBufferLockBaseAddress(a, .readOnly) == kCVReturnSuccess else { return false }
    defer { CVPixelBufferUnlockBaseAddress(a, .readOnly) }
    guard CVPixelBufferLockBaseAddress(b, .readOnly) == kCVReturnSuccess else { return false }
    defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
    guard let p = CVPixelBufferGetBaseAddress(a), let q = CVPixelBufferGetBaseAddress(b) else { return false }
    let strideA = CVPixelBufferGetBytesPerRow(a), strideB = CVPixelBufferGetBytesPerRow(b)
    for y in 0..<h where memcmp(p.advanced(by: y * strideA), q.advanced(by: y * strideB), w * 4) != 0 { return false }
    return true
}

// Hide a moved or changed caption as soon as a new frame arrives. OCR can
// take longer than a scroll gesture. Sparse samples of the source rows also
// let unchanged paragraphs stay on screen when only a caret or button moves.
func stableCaptions(_ rows: [ScreenLine], from before: CVPixelBuffer, to after: CVPixelBuffer) -> [ScreenLine] {
    let width = CVPixelBufferGetWidth(before), height = CVPixelBufferGetHeight(before)
    guard !rows.isEmpty, width == CVPixelBufferGetWidth(after), height == CVPixelBufferGetHeight(after),
          CVPixelBufferLockBaseAddress(before, .readOnly) == kCVReturnSuccess else { return [] }
    defer { CVPixelBufferUnlockBaseAddress(before, .readOnly) }
    guard CVPixelBufferLockBaseAddress(after, .readOnly) == kCVReturnSuccess else { return [] }
    defer { CVPixelBufferUnlockBaseAddress(after, .readOnly) }
    guard let a = CVPixelBufferGetBaseAddress(before)?.assumingMemoryBound(to: UInt8.self),
          let b = CVPixelBufferGetBaseAddress(after)?.assumingMemoryBound(to: UInt8.self) else { return [] }
    let strideA = CVPixelBufferGetBytesPerRow(before), strideB = CVPixelBufferGetBytesPerRow(after)
    return rows.filter { line in
        line.sourceBands.allSatisfy { band in
            var changed = 0
            for row in 0..<5 {
                let y = min(height-1, max(0, Int((1 - band.box.maxY + (CGFloat(row)+0.5)/5 * band.box.height) * CGFloat(height))))
                for column in 0..<32 {
                    let x = min(width-1, max(0, Int((band.box.minX + (CGFloat(column)+0.5)/32 * band.box.width) * CGFloat(width))))
                    let l = y * strideA + x*4, r = y * strideB + x*4
                    if (0..<3).contains(where: { abs(Int(a[l+$0]) - Int(b[r+$0])) > 26 }) {
                        changed += 1
                        if changed >= 5 { return false }
                    }
                }
            }
            return true
        }
    }
}

private final class RegionStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "local.dictation.live-frames", qos: .utility)
    private let frames: AsyncStream<RegionFrame>.Continuation
    private let stopped: @Sendable (Error) -> Void
    init(frames: AsyncStream<RegionFrame>.Continuation, stopped: @escaping @Sendable (Error) -> Void) {
        self.frames = frames; self.stopped = stopped
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid,
              let values = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = values.first?[.status] as? Int, let state = SCFrameStatus(rawValue: raw) else { return }
        if state == .complete, let pixel = sample.imageBuffer { frames.yield(.pixels(pixel)) }
        if state == .blank || state == .suspended || state == .stopped { frames.yield(.blank) }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { frames.finish(); stopped(error) }
    func finish() { frames.finish() }
}

@MainActor
final class LiveScreenTranslation: NSObject {
    private struct LiveError: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }
    private let picker = RegionPicker()
    private let selectedTarget: () -> LanguageChoice
    private let selectedSource: () -> Locale?
    private let changed: () -> Void
    private let log = Logger(subsystem: "local.codexskills.dictationrelay", category: "ScreenTranslation")
    private var selectionTime: TimeInterval?
    private var stream: SCStream?
    private var output: RegionStreamOutput?
    private var opening: Task<Void, Never>?
    private var ocr: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private var session = UUID()
    private var revision = UUID()
    private var captions: RegionCaptions?
    private var visible = [ScreenLine]()
    private var cache = [String: String]()
    private var failed = Set<String>()
    private var region: ScreenRegion?
    private var useAccount = false
    private var lastSource: Locale?
    private var target: LanguageChoice?
    private(set) var selecting = false
    private(set) var running = false
    private(set) var needsAccount = false
    private(set) var notice = ""
    var canRetry: Bool { visible.contains { failed.contains($0.text) } }
    var fullText: String { visible.map { line in
        var caption = line; caption.text = cache[line.text] ?? line.text
        return caption.displayText
    }.joined(separator: "\n") }

    init(target: @escaping () -> LanguageChoice, source: @escaping () -> Locale? = { nil }, changed: @escaping () -> Void) {
        selectedTarget = target; selectedSource = source; self.changed = changed
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(displayChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(systemSleep),
            name: NSWorkspace.willSleepNotification, object: nil)
    }

    @objc private func systemSleep() { if running || selecting { stop() } }
    @objc private func displayChanged() {
        if selecting { stop(); return }
        if let region, !NSScreen.screens.contains(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == region.display &&
            $0.frame == region.displayFrame && $0.backingScaleFactor == region.scale
        }) { stop(message: "顯示器已更改，請重新圈選。") }
    }

    func select() {
        stop()
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            stop(message: "請開啟聽寫翻譯嘅螢幕錄製權限，再圈選範圍。")
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) }
            return
        }
        selecting = true; changed()
        let id = session
        picker.show { [weak self] picked in
            guard let self, self.session == id else { return }
            self.selecting = false
            guard let picked else { self.stop(); return }
            self.open(picked, id: id)
        }
    }

    private func open(_ picked: ScreenRegion, id: UUID) {
        selectionTime = ProcessInfo.processInfo.systemUptime
        region = picked; target = selectedTarget(); running = true
        let source = selectedSource()
        let overlay = RegionCaptions(region: picked)
        captions = overlay; changed()
        opening = Task { [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                try Task.checkCancellation()
                guard session == id else { return }
                guard let display = content.displays.first(where: { $0.displayID == picked.display }) else {
                    throw LiveError(reason: "搵唔到所選顯示器，請重新圈選。")
                }
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                let filter: SCContentFilter
                if !own.isEmpty {
                    filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                } else {
                    let windows = content.windows.filter { $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier || $0.windowID == CGWindowID(overlay.panel.windowNumber) }
                    guard windows.contains(where: { $0.windowID == CGWindowID(overlay.panel.windowNumber) }) else {
                        throw LiveError(reason: "未能排除譯文圖層，請重新圈選。")
                    }
                    filter = SCContentFilter(display: display, excludingWindows: windows)
                }
                let config = SCStreamConfiguration()
                config.sourceRect = picked.sourceRect
                config.width = max(2, Int((picked.frame.width * picked.scale).rounded()))
                config.height = max(2, Int((picked.frame.height * picked.scale).rounded()))
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.sRGB
                config.minimumFrameInterval = CMTime(value: 1, timescale: 5)
                config.queueDepth = 3; config.showsCursor = false; config.capturesAudio = false
                let (frames, feed) = AsyncStream<RegionFrame>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let receiver = RegionStreamOutput(frames: feed) { [weak self] _ in
                    Task { @MainActor in
                        if let self, self.session == id { self.stop(message: "範圍擷取已停止，請重新圈選。") }
                    }
                }
                let active = SCStream(filter: filter, configuration: config, delegate: receiver)
                try active.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: receiver.queue)
                output = receiver; stream = active
                ocr = Task.detached(priority: .userInitiated) { [weak self] in
                    do {
                        let reader = ScreenReader(source: source)
                        var previous: CVPixelBuffer?
                        var previousRows = [ScreenLine]()
                        for await frame in frames {
                            try Task.checkCancellation()
                            let rows: [ScreenLine]
                            switch frame {
                            case .blank: previous = nil; rows = []
                            case .pixels(let pixel):
                                if let previous {
                                    if samePixels(previous, pixel) { continue }
                                    let stable = stableCaptions(previousRows, from: previous, to: pixel)
                                    if stable.count != previousRows.count { await self?.hideChanged(stable, id: id) }
                                }
                                previous = pixel
                                let recognized = try await reader.lines(in: pixel)
                                rows = ScreenLine.paragraphs(CaptionSurface.apply(to: recognized, in: pixel))
                            }
                            previousRows = rows
                            await self?.accept(rows, id: id)
                        }
                    } catch {
                        if !Task.isCancelled { await self?.captureFailed(id) }
                    }
                }
                try await active.startCapture()
                if session != id { try? await active.stopCapture() }
            } catch {
                if !Task.isCancelled && session == id { stop(message: error.localizedDescription) }
            }
        }
    }

    private func captureFailed(_ id: UUID) {
        if session == id { stop(message: "未能辨認所選範圍，請重新圈選。") }
    }

    func stop(message: String = "") {
        session = UUID(); revision = UUID()
        picker.close(); opening?.cancel(); opening = nil
        output?.finish(); ocr?.cancel(); ocr = nil; worker?.cancel(); worker = nil
        if let stream { Task { try? await stream.stopCapture() } }
        stream = nil; output = nil
        captions?.close(); captions = nil; visible = []; cache = [:]; failed = []
        target = nil; lastSource = nil; useAccount = false; region = nil; selectionTime = nil
        selecting = false; running = false; needsAccount = false; notice = message; changed()
    }

    func targetChanged(force: Bool = false) {
        guard running, force || target?.name != selectedTarget().name else { return }
        if force, let region {
            let permission = useAccount
            stop(); useAccount = permission
            open(region, id: session)
            return
        }
        revision = UUID(); worker?.cancel(); worker = nil
        target = selectedTarget(); cache = [:]; failed = []; needsAccount = false; notice = ""
        paint(); changed(); translateVisible()
    }

    func enableAccountForRegion() {
        guard running && needsAccount else { return }
        useAccount = true; failed = []; needsAccount = false; notice = ""; changed(); translateVisible()
    }
    func retryMissing() {
        failed.removeAll(); updateNotice(); translateVisible()
    }

    private func hideChanged(_ stable: [ScreenLine], id: UUID) {
        guard session == id, running else { return }
        visible = stable
        paint(); updateNotice()
    }

    private func accept(_ rows: [ScreenLine], id: UUID) {
        guard session == id, running, visible != rows else { return }
        let previousTexts = visible.map(\.text)
        visible = rows
        if previousTexts != rows.map(\.text), !rows.isEmpty,
           let hint = DraftTranslation.screenSource(rows.map(\.text).joined(separator: "\n")), hint != lastSource {
            lastSource = hint
            if !useAccount { failed.removeAll() }
        }
        if cache.count > 256 { let keep = Set(rows.map(\.text)); cache = cache.filter { keep.contains($0.key) } }
        if failed.count > 128 { failed.formIntersection(rows.map(\.text)) }
        paint(); updateNotice(); translateVisible()
    }

    private func paint() {
        let translatedRows: [ScreenLine] = visible.compactMap { line in
            guard let translated = cache[line.text], translated != line.text else { return nil }
            var caption = line
            caption.text = translated
            return caption
        }
        captions?.display(translatedRows, obstacles: visible.map(\.box))
        if let start = selectionTime, !translatedRows.isEmpty, let captions {
            captions.panel.displayIfNeeded()
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            log.notice("First translated caption displayed in \(ms, privacy: .public) ms")
            selectionTime = nil
        }
    }
    private func updateNotice() {
        let count = visible.filter { failed.contains($0.text) }.count
        let missing = count > 0
        let offer = missing && !useAccount
        let message = missing ? "仲有 \(count) 段未譯 · 可重試或喺設定指定畫面原文" : ""
        if offer != needsAccount || message != notice { needsAccount = offer; notice = message; changed() }
    }

    private func translateVisible() {
        guard worker == nil, running, let target,
              visible.contains(where: { cache[$0.text] == nil && !failed.contains($0.text) }) else { return }
        let id = revision
        worker = Task { [weak self] in
            guard let self else { return }
            defer { if revision == id { worker = nil } }
            while !Task.isCancelled, revision == id {
                var texts = [String]()
                for row in visible where cache[row.text] == nil && !failed.contains(row.text) && !texts.contains(row.text) {
                    texts.append(row.text)
                    if texts.count == 8 { break }
                }
                guard !texts.isEmpty else { break }
                let hint = selectedSource()
                let input = texts.map { (text: $0, source: hint ?? DraftTranslation.screenSource($0) ?? self.lastSource) }
                await DraftTranslation.screenBatch(input, to: target) { [weak self] source, value in
                    guard let self, self.revision == id, !Task.isCancelled else { return }
                    self.cache[source] = value
                    self.paint()
                }
                guard !Task.isCancelled, revision == id else { return }
                for source in texts where cache[source] == nil && visible.contains(where: { $0.text == source }) {
                    if useAccount {
                        let value = try? await AccountTranslation.translate(source, target: target.name)
                        guard !Task.isCancelled, revision == id else { return }
                        if let value, SpeechRevision.screenIssue(value, source: source, target: target) == nil { cache[source] = value; paint(); continue }
                    }
                    failed.insert(source)
                }
                updateNotice()
            }
        }
    }
}
