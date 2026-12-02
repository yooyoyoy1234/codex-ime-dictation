import AppKit

@main enum LiveRegionTest {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard let screen = NSScreen.screens.first else { fatalError("Requires a display") }
        let offset = NSPoint(x: screen.frame.minX + 70, y: screen.frame.minY + 95)
        let area = CGRect(origin: offset, size: CGSize(width: 500, height: 160))
        let region = ScreenRegion(screen: screen, frame: area)!
        precondition(region.sourceRect.minX == 70 && region.sourceRect.minY == screen.frame.height - 95 - 160)
        precondition(ScreenRegion(screen: screen, frame: CGRect(origin: offset, size: CGSize(width: 2, height: 3))) == nil)
        let view = RegionCaptions(region: region)
        defer { view.close() }
        let first = ScreenLine(text: "駅はどこですか？", box: CGRect(x: 0.12, y: 0.58, width: 0.48, height: 0.16))
        let next = ScreenLine(text: "明日出発します。", box: CGRect(x: 0.3, y: 0.15, width: 0.42, height: 0.16))
        view.display([first, next])
        let fields = view.panel.contentView!.subviews.compactMap { $0 as? NSTextField }
        precondition(fields.map(\.stringValue) == [first.text, next.text])
        precondition(view.panel.ignoresMouseEvents && view.panel.frame == area)
        let light = CaptionSurface(corners: Array(repeating: 0xECF5F8, count: 4))
        let dark = CaptionSurface(corners: Array(repeating: 0x252934, count: 4))
        precondition(light.darkInk && !dark.darkInk)
        var lightLine = first; lightLine.bands = [CaptionBand(box: first.box, surface: light)]
        var darkLine = next; darkLine.bands = [CaptionBand(box: next.box, surface: dark)]
        view.display([lightLine, darkLine])
        let colors = fields.map { $0.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor }
        precondition(colors == [.black, .white])
        precondition(!fields[0].drawsBackground && view.panel.contentView!.subviews[0] === fields[0])
        for (field, original) in zip(fields, [first, next]) {
            let midpoint = CGPoint(x: (original.box.midX * area.width), y: (original.box.midY * area.height))
            precondition(field.frame.contains(midpoint), "Translation must cover the original line")
        }
        let p1 = ScreenLine(text: "我用測試字卡驗證過。第一句原位顯示「駅はどこですか？」",box:CGRect(x:0.03,y:0.60,width:0.84,height:0.10))
        let p2 = ScreenLine(text: "換句兼移位之後，譯文跟到新位置。",box:CGRect(x:0.03,y:0.46,width:0.72,height:0.10))
        let groups = ScreenLine.paragraphs([p1,p2])
        precondition(groups.count == 1 && groups[0].rowCount == 2)
        view.display(groups)
        let paragraph = view.panel.contentView!.subviews[0] as! NSTextField
        let font = paragraph.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        precondition(font.pointSize >= 11 && paragraph.maximumNumberOfLines == 2)
        precondition(paragraph.frame.maxX <= groups[0].box.maxX * area.width + 0.01,
                     "A long translation cannot square off the bubble corner")
        precondition(groups[0].sourceBands.count == 2, "Leave the interline background untouched")
        let bullet = ScreenLine(text: "• 第二條獨立嘅建議", box: p2.box)
        let items = ScreenLine.paragraphs([p1, bullet])
        precondition(items.count == 2 && items[1].marker == "•" && items[1].text == "第二條獨立嘅建議")
        let decimal = ScreenLine(text: "3.14", box: p2.box)
        precondition(ScreenLine.paragraphs([decimal])[0].marker.isEmpty)
        let button = ScreenLine(text: "儲存", box: CGRect(x: 0.73, y: 0.58, width: 0.1, height: 0.16))
        var long = first; long.text = "A translation that does not fit before the next button"
        var extraWidth = dark; extraWidth.clearWidthOnRight = 0.3
        long.bands = [CaptionBand(box: first.box, surface: extraWidth)]
        view.display([long], obstacles: [first.box, button.box])
        let clipped = view.panel.contentView!.subviews[0]
        precondition(clipped.frame.maxX <= button.box.minX * area.width + 0.01)
        view.display([next])
        precondition(view.panel.contentView!.subviews.count == 1)
        view.display([])
        precondition(view.panel.contentView!.subviews.isEmpty)
        print("PASS cropped display coordinates, text positions, click-through and clearing")
    }
}
