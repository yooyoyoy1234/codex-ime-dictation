import AppKit
import ApplicationServices
import AVFoundation
import Carbon

enum VoiceAX {
    static let voiceTerms = ["voice message","voice note","audio message","voicemessage","audiomessage","pttmessage",
                             "語音訊息","話音訊息","語音信息","語音消息","语音消息","语音信息","音声メッセージ","ボイスメッセージ","mensaje de voz","message vocal","sprachnachricht","mensagem de voz"]
    static func isAudioCell(_ item:AXUIElement, label:String) -> Bool {
        let first = label.components(separatedBy:CharacterSet(charactersIn:",，、\n")).first?.lowercased() ?? ""
        guard voiceTerms.contains(where:{first.contains($0) && first.count <= $0.count+7}) else { return false }
        let help = (read(item,kAXHelpAttribute) as? String ?? "").lowercased()
        return VoiceMessageStamp(label:label).seconds != nil || ["play","播放","再生","reproducir","lecture","wiedergeben","riprod"].contains(where:help.contains)
    }
    static func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element,key as CFString,&value) == .success ? value : nil
    }
    static func element(_ e: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = read(e,key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    static func list(_ e: AXUIElement, _ key: String = kAXChildrenAttribute) -> [AXUIElement] { read(e,key) as? [AXUIElement] ?? [] }
    static func role(_ e: AXUIElement) -> String { read(e,kAXRoleAttribute) as? String ?? "" }
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = read(e,kAXPositionAttribute), let s = read(e,kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue,.cgPoint,&origin), AXValueGetValue(s as! AXValue,.cgSize,&size), size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin,size: size)
    }
    static func hit(_ root: AXUIElement, _ pos: CGPoint) -> AXUIElement? {
        var result: AXUIElement?
        return AXUIElementCopyElementAtPosition(root,Float(pos.x),Float(pos.y),&result) == .success ? result : nil
    }
    static func ancestors(_ start: AXUIElement, count: Int = 9) -> [AXUIElement] {
        var answer = [start], next = start
        for _ in 0..<count {
            guard let parent = element(next,kAXParentAttribute), !CFEqual(parent,next) else { break }
            answer.append(parent); next = parent
            if role(parent) == kAXWindowRole || role(parent) == kAXApplicationRole { break }
        }
        return answer
    }
    static func descend(_ root: AXUIElement, limit: Int = 120, match: (AXUIElement) -> Bool) -> AXUIElement? {
        var queue = [root], index = 0
        while index < queue.count && index < limit {
            let e = queue[index]; index += 1
            if match(e) { return e }
            if queue.count < limit { queue.append(contentsOf: list(e).prefix(limit - queue.count)) }
        }
        return nil
    }
    static func normalized(_ text: String) -> String {
        let clean = text.components(separatedBy:.controlCharacters).joined()
        return clean.folding(options:[.diacriticInsensitive,.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn:".…⋯:：&")))
    }
    static func hasLabel(_ e:AXUIElement, in names:Set<String>) -> Bool {
        [kAXTitleAttribute,kAXDescriptionAttribute,kAXValueAttribute].contains { key in
            guard let text = read(e,key) as? String, text.utf16.count <= 100 else { return false }
            return names.contains(normalized(text))
        }
    }
    static func supports(_ action:String, on e:AXUIElement) -> Bool {
        var names: CFArray?
        return AXUIElementCopyActionNames(e,&names) == .success && (names as? [String] ?? []).contains(action)
    }
    static func press(_ e: AXUIElement) -> Bool {
        read(e,kAXEnabledAttribute) as? Bool != false && AXUIElementPerformAction(e,kAXPressAction as CFString) == .success
    }
    static func cocoa(_ r: CGRect) -> NSRect {
        NSRect(x:r.minX,y:(NSScreen.screens.first?.frame.maxY ?? 0)-r.maxY,width:r.width,height:r.height)
    }
}

@MainActor struct VoiceMessageAnchor {
    let app: NSRunningApplication
    let root: AXUIElement
    let window: AXUIElement
    let item: AXUIElement?
    let point: CGPoint
    let initial: CGRect
    let windowOrigin: CGPoint
    var signature:Int? = nil
    var conversationHeader:AXUIElement?
    var expectedHeader:String?

    func guardingConversation() -> Self {
        var copy = self
        copy.conversationHeader = VoiceAX.descend(window,limit:500) {VoiceAX.read($0,kAXIdentifierAttribute) as? String == "NavigationBar_HeaderViewButton"}
        copy.expectedHeader = copy.conversationHeader.flatMap { VoiceAX.read($0,kAXDescriptionAttribute) as? String }
        return copy
    }

    var sameMessage:Bool {
        if let conversationHeader, let expectedHeader,
           VoiceAX.read(conversationHeader,kAXDescriptionAttribute) as? String != expectedHeader { return false }
        guard let signature, let item else { return true }
        return (VoiceAX.read(item,kAXDescriptionAttribute) as? String)?.hashValue == signature
    }

    var windowFrame: NSRect? { VoiceAX.frame(window).map(VoiceAX.cocoa) }
    func refreshed() -> Self? {
        guard item != nil, sameMessage, sameWindow(), let win = VoiceAX.frame(window) else { return nil }
        let d = CGPoint(x:win.minX-windowOrigin.x,y:win.minY-windowOrigin.y)
        guard let next = Self.at(CGPoint(x:point.x+d.x,y:point.y+d.y),in:app,explicit:false),
              CFEqual(next.window,window), signature == nil || next.signature == signature,
              initial.offsetBy(dx:d.x,dy:d.y).insetBy(dx:-4,dy:-4).intersects(next.initial) else { return nil }
        var result = next
        result.conversationHeader = conversationHeader; result.expectedHeader = expectedHeader
        return result
    }

    var isFront: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier && !app.isTerminated }
    func sameWindow() -> Bool {
        guard isFront, let now = VoiceAX.element(root,kAXFocusedWindowAttribute) else { return false }
        return CFEqual(window,now)
    }
    func visibleFrame() -> NSRect? {
        guard sameWindow(), sameMessage, let win = VoiceAX.frame(window) else { return nil }
        let rect: CGRect
        if let item {
            guard let current = VoiceAX.frame(item) else { return nil }
            rect = current
        } else { rect = initial.offsetBy(dx: win.minX-windowOrigin.x,dy: win.minY-windowOrigin.y) }
        guard win.intersection(rect).height >= min(15,rect.height), win.intersection(rect).width >= min(20,rect.width) else { return nil }
        return VoiceAX.cocoa(rect)
    }

    static func at(_ point: CGPoint, in app: NSRunningApplication, explicit: Bool) -> VoiceMessageAnchor? {
        guard !app.isTerminated, NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.16)
        guard let window = VoiceAX.element(root,kAXFocusedWindowAttribute), let win = VoiceAX.frame(window), win.contains(point),
              VoiceAX.list(window,"AXSheets").isEmpty else { return nil }
        var item: AXUIElement?, frame: CGRect?
        if let hit = VoiceAX.hit(root,point) {
            let ancestors = VoiceAX.ancestors(hit)
            for e in ancestors {
                guard let f = VoiceAX.frame(e), f.width <= 850, f.height <= 200 else { continue }
                if [kAXWindowRole,kAXApplicationRole,kAXMenuRole,kAXMenuItemRole].contains(VoiceAX.role(e)) { break }
                let info = [kAXIdentifierAttribute,kAXDescriptionAttribute,kAXTitleAttribute,kAXHelpAttribute,kAXRoleDescriptionAttribute]
                    .compactMap { VoiceAX.read(e,$0) as? String }.joined(separator:" ").lowercased()
                if VoiceAX.voiceTerms.contains(where:info.contains) { item = e; frame = f; break }
                if f.width >= 105, f.height >= 25, f.height <= 100, VoiceAX.role(e) != kAXStaticTextRole {
                    // Some Catalyst builds expose the player as a Play button and elapsed time.
                    let playWords = ["play", "播放", "再生", "reproducir", "lecture", "wiedergabe"]
                    let play = VoiceAX.descend(e,limit:16) { control in
                        guard VoiceAX.role(control) == kAXButtonRole else { return false }
                        return [kAXTitleAttribute,kAXDescriptionAttribute].contains { key in
                            playWords.contains(VoiceAX.normalized(VoiceAX.read(control,key) as? String ?? ""))
                        }
                    }
                    if play != nil, VoiceAX.descend(e,limit:16,match:{ control in
                        guard VoiceAX.role(control) == kAXStaticTextRole else { return false }
                        return [kAXValueAttribute,kAXTitleAttribute].contains { key in
                            (VoiceAX.read(control,key) as? String)?.range(of:#"^\d{1,2}:\d{2}$"#,options:.regularExpression) != nil
                        }
                    }) != nil { item = e; frame = f; break }
                }
            }
            // Catalyst may identify the player or waveform as a small child of the message.
            if let small = frame, small.width < 100,
               let group = ancestors.first(where: { e in
                   guard VoiceAX.role(e) == kAXGroupRole, let f = VoiceAX.frame(e) else { return false }
                   return (110...490).contains(f.width) && (30...100).contains(f.height) && f.contains(point)
               }), let outer = VoiceAX.frame(group) { frame = outer; item = group }
            if explicit, frame == nil {
                frame = ancestors.compactMap(VoiceAX.frame).first(where: {
                    (110...520).contains($0.width) && (26...110).contains($0.height) && $0.contains(point)
                })
            }
        }
        guard item != nil || explicit else { return nil }
        let rect = frame ?? CGRect(x:point.x-7,y:point.y-7,width:14,height:14)
        let signature = item.flatMap { e -> Int? in
            guard VoiceAX.read(e,kAXIdentifierAttribute) as? String == "WAMessageBubbleTableViewCell" else {return nil}
            return (VoiceAX.read(e,kAXDescriptionAttribute) as? String)?.hashValue
        }
        return .init(app:app, root:root, window:window, item:item, point:point, initial:rect, windowOrigin:win.origin,signature:signature)
    }
}

@MainActor enum WhatsAppVoiceExport {
    static let menuEventTag: Int64 = 0x524C59564D
    private static let download = Set(["save to downloads","儲存至下載項目","儲存至「下載項目」","储存到下载项目","保存到下载","ダウンロードに保存","enregistrer dans les téléchargements","in downloads sichern","guardar en descargas","save to downloads folder","保存至下载项目","存储到下载","保存到“下载”","存储到“下载项”","儲存到下載項目","儲存至下載","ダウンロードに保存する","salva in download","salvar em downloads","opslaan in downloads","сохранить в загрузки","다운로드에 저장","gem i overførsler","spara i hämtade filer","lagre i nedlastinger"].map(VoiceAX.normalized))
    private static let alternateSave = Set(["save as","儲存為","另存為","另存为","存储为","名前を付けて保存","別名で保存","guardar como","enregistrer sous","sichern unter","speichern unter","salva con nome","сохранить как"].map(VoiceAX.normalized))
    private static let menuButton = Set(["message options","more options","message menu","more actions","訊息選項","更多選項","更多動作","訊息選單","消息选项","更多选项","その他のオプション"].map(VoiceAX.normalized))
    private static func wait<T>(_ seconds: Double, _ check: () -> T?) async throws -> T? {
        let until = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            try Task.checkCancellation()
            if let value = check() { return value }
            try await Task.sleep(nanoseconds: 70_000_000)
        } while ProcessInfo.processInfo.systemUptime < until
        return nil
    }

    private static func action(in container:AXUIElement, named names:Set<String>, limit:Int = 65) -> AXUIElement? {
        guard let label = VoiceAX.descend(container,limit:limit,match:{ element in
            let role = VoiceAX.role(element)
            return [kAXMenuItemRole,kAXButtonRole,kAXStaticTextRole,kAXGroupRole].contains(role) && VoiceAX.hasLabel(element,in:names)
        }) else { return nil }
        return VoiceAX.ancestors(label,count:3).first { candidate in
            !CFEqual(candidate,container) && VoiceAX.supports(kAXPressAction,on:candidate) && VoiceAX.read(candidate,kAXEnabledAttribute) as? Bool != false
        }
    }

    private static func menuAction(_ a:VoiceMessageAnchor) -> AXUIElement? {
        var seeds = [VoiceAX.element(a.root,kAXFocusedUIElementAttribute),VoiceAX.element(a.root,"AXShownMenuUIElement"),a.item.flatMap{VoiceAX.element($0,"AXShownMenuUIElement")}].compactMap{$0}
        // macOS hosts this Catalyst menu in a separate WindowServer surface. It
        // can open upwards and does not appear in the chat's AXWindows array.
        let surfacesInfo = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
        let system = AXUIElementCreateSystemWide()
        let selectedFrame = a.item.flatMap(VoiceAX.frame) ?? a.initial
        for info in surfacesInfo {
            guard info[kCGWindowOwnerPID as String] as? Int32 == a.app.processIdentifier,
                  let level = info[kCGWindowLayer as String] as? Int, level > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation:bounds),
                  rect.width >= 70, rect.width <= 650, rect.height >= 30,
                  rect.intersects(selectedFrame.insetBy(dx:-42,dy:-42)) else { continue }
            for ratio in [0.5,0.25,0.75] {
                let p = CGPoint(x:rect.midX,y:rect.minY+rect.height*ratio)
                if let hit = VoiceAX.hit(system,p) {
                    var owner: pid_t = 0
                    if AXUIElementGetPid(hit,&owner) == .success, owner == a.app.processIdentifier { seeds.append(hit) }
                }
            }
        }
        for (x,y) in [(9,12),(-9,12),(9,-12),(-9,-12),(42,44),(-42,44),(42,-44),(-42,-44)] {
            if let hit = VoiceAX.hit(a.root,CGPoint(x:a.point.x+CGFloat(x),y:a.point.y+CGFloat(y))) { seeds.append(hit) }
        }
        var seen = [AXUIElement]()
        func fromMenu(_ element:AXUIElement) -> AXUIElement? {
            guard !seen.contains(where:{CFEqual($0,element)}) else { return nil }
            seen.append(element)
            return action(in:element,named:download)
        }
        for seed in seeds {
            for e in VoiceAX.ancestors(seed) where VoiceAX.role(e) == kAXMenuRole || VoiceAX.role(e) == "AXPopover" {
                if let save = fromMenu(e) { return save }
            }
        }
        // Catalyst can anchor its context menu to the trailing edge of the bubble,
        // away from the click. It may publish a group of buttons instead of AXMenu.
        let surfaces = VoiceAX.list(a.root,kAXWindowsAttribute) + VoiceAX.list(a.root).filter { VoiceAX.role($0) == kAXMenuRole }
        for surface in surfaces {
            if let menu = VoiceAX.descend(surface,limit:240,match:{ [kAXMenuRole,"AXPopover"].contains(VoiceAX.role($0)) }),
               let save = fromMenu(menu) { return save }
            guard let save = action(in:surface,named:download,limit:260) else { continue }
            // Restrict a non-menu surface to the actual media action group.
            for group in VoiceAX.ancestors(save,count:5).dropFirst() {
                if CFEqual(group,a.window) || [kAXApplicationRole,kAXMenuBarRole].contains(VoiceAX.role(group)) { break }
                if action(in:group,named:alternateSave) != nil { return save }
            }
        }
        return nil
    }

    private static func nativeDownload(_ a:VoiceMessageAnchor) -> Bool {
        guard let cell=a.item, a.sameWindow(), a.sameMessage else { return false }
        var entries:CFArray?
        guard AXUIElementCopyActionNames(cell,&entries) == .success else { return false }
        for name in entries as? [String] ?? [] {
            var description:CFString?
            _ = AXUIElementCopyActionDescription(cell,name as CFString,&description)
            if [name,description as String? ?? ""].contains(where:{download.contains(VoiceAX.normalized($0))}) {
                return AXUIElementPerformAction(cell,name as CFString) == .success
            }
        }
        return false
    }

    private static func revealDownloadAction(_ a: VoiceMessageAnchor) async throws -> AXUIElement? {
        guard let cell = a.item, a.sameWindow(), a.sameMessage else { return nil }
        if VoiceAX.supports(kAXShowMenuAction,on:cell) {
            _ = AXUIElementPerformAction(cell,kAXShowMenuAction as CFString)
            if let action = try await wait(0.25,{ a.isFront ? menuAction(a) : nil }) { return action }
        }
        let chain = VoiceAX.hit(a.root,a.point).map { VoiceAX.ancestors($0,count:6) } ?? []
        if let button = chain.first(where:{ e in
            guard let f = VoiceAX.frame(e), f.width < 96, f.height < 70 else {return false}
            return [kAXButtonRole,kAXMenuButtonRole,kAXPopUpButtonRole].contains(VoiceAX.role(e)) && VoiceAX.hasLabel(e,in:menuButton)
        }), VoiceAX.press(button), let action = try await wait(0.35,{ a.isFront ? menuAction(a) : nil }) {return action}
        guard try await clickOptions(a) else {return nil}
        return try await wait(1,{ a.isFront ? menuAction(a) : nil })
    }

    // Catalyst only reveals this particular control under the pointer. Hide the
    // cursor while dispatching each event, then restore before looking for the
    // menu, handling the export or allowing a macOS access prompt to appear.
    private static func clickOptions(_ a:VoiceMessageAnchor) async throws -> Bool {
        guard a.app.bundleIdentifier == WhatsAppVoiceButton.whatsApp, a.sameWindow(),a.sameMessage,
              let cell = a.item,VoiceAX.read(cell,kAXIdentifierAttribute) as? String == "WAMessageBubbleTableViewCell",
              VoiceAX.role(cell) == kAXStaticTextRole, let rect = VoiceAX.frame(cell),
              (150...630).contains(rect.width),(38...122).contains(rect.height) else {return false}
        let point = CGPoint(x:rect.maxX-14,y:rect.minY+14)
        func available() -> Bool {
            guard !IsSecureEventInputEnabled(), NSEvent.pressedMouseButtons == 0, a.sameWindow(),a.sameMessage,
                  VoiceAX.frame(cell) == rect,let hit = VoiceAX.hit(AXUIElementCreateSystemWide(),point) else {return false}
            return VoiceAX.ancestors(hit).contains(where:{CFEqual($0,cell)})
        }
        // Never initiate a synthetic hover during a real drag or while the user is moving.
        guard try await wait(0.45,{
            guard a.isFront, NSEvent.pressedMouseButtons == 0,
                  CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:.mouseMoved) > 0.18 else {return nil as Bool?}
            return true
        }) != nil, available(), let start = CGEvent(source:nil)?.location else {return false}
        let source = CGEventSource(stateID:.privateState)
        guard let move = CGEvent(mouseEventSource:source,mouseType:.mouseMoved,mouseCursorPosition:point,mouseButton:.left),
              let down = CGEvent(mouseEventSource:source,mouseType:.leftMouseDown,mouseCursorPosition:point,mouseButton:.left),
              let up = CGEvent(mouseEventSource:source,mouseType:.leftMouseUp,mouseCursorPosition:point,mouseButton:.left) else {return false}
        for event in [move,down,up] {event.setIntegerValueField(.eventSourceUserData,value:menuEventTag)}
        for event in [down,up] {event.setIntegerValueField(.mouseEventClickState,value:1)}
        // The session tap lets Catalyst route the event to its native control.
        // Restore after each event is accepted. Never leave the pointer over the
        // bubble while waiting for hover, mouse-up, a menu or a file to arrive.
        func sendAndRestore(_ event:CGEvent) -> Bool {
            let display = CGMainDisplayID()
            guard let before = CGEvent(source:nil)?.location, CGDisplayHideCursor(display) == .success else {return false}
            defer { _ = CGDisplayShowCursor(display) }
            event.post(tap:.cgSessionEventTap)
            let deadline = ProcessInfo.processInfo.systemUptime + 0.008
            repeat {
                guard let now = CGEvent(source:nil)?.location else {break}
                if hypot(now.x-point.x,now.y-point.y) < 1.6 {break}
                usleep(150)
            } while ProcessInfo.processInfo.systemUptime < deadline
            if let now = CGEvent(source:nil)?.location,
               hypot(now.x-point.x,now.y-point.y) < 2 || hypot(now.x-before.x,now.y-before.y) < 2 {
                _ = CGWarpMouseCursorPosition(before)
            }
            return true
        }
        guard sendAndRestore(move) else {return false}
        try await Task.sleep(nanoseconds:110_000_000)
        guard let now = CGEvent(source:nil)?.location, hypot(start.x-now.x,start.y-now.y) < 3,
              available(), sendAndRestore(down) else {return false}
        do {try await Task.sleep(nanoseconds:40_000_000)}
        catch { if !sendAndRestore(up) { up.postToPid(a.app.processIdentifier) };throw error }
        if !sendAndRestore(up) { up.postToPid(a.app.processIdentifier) }
        return true
    }
    private static func sheet(_ a: VoiceMessageAnchor) -> AXUIElement? {
        if let s = VoiceAX.list(a.window,"AXSheets").first { return s }
        if let w = VoiceAX.element(a.root,kAXFocusedWindowAttribute), !CFEqual(w,a.window),
           VoiceAX.role(w) == kAXSheetRole || (VoiceAX.read(w,kAXSubroleAttribute) as? String == kAXDialogSubrole) { return w }
        return VoiceAX.list(a.window).first(where:{ VoiceAX.role($0) == kAXSheetRole })
    }
    static func isRecentDownloadNotice(_ text:String) -> Bool {
        let value = VoiceAX.normalized(text)
        guard value.count < 320, !["overwrite","replace","覆寫","取代","覆蓋","覆盖","上書き"].contains(where:value.contains) else {return false}
        let markers = [
            ["此音訊","最近","下載","再次儲存"], ["音频","最近","下载","再次","保存"], ["音频","最近","下载","再次","储存"],
            ["audio","recently","download","save","again"], ["voice message","recently","download","save","again"],
            ["オーディオ","ダウンロード","保存","もう一度"], ["audio","descargas","guardar","nuevo"],
            ["audio","téléchargements","enregistrer","nouveau"], ["audio","downloads","gespeichert","erneut"]
        ]
        return markers.contains { parts in parts.allSatisfy(value.contains) }
    }
    private static func repeatDownloadButton(_ a:VoiceMessageAnchor) -> AXUIElement? {
        guard a.isFront, !IsSecureEventInputEnabled(), let dialog = sheet(a) ?? VoiceAX.descend(a.window,limit:35,match:{VoiceAX.role($0)==kAXSheetRole}),
              VoiceAX.read(dialog,kAXSubroleAttribute) as? String == "AXModalAlert",
              VoiceAX.ancestors(dialog,count:4).contains(where:{CFEqual($0,a.window)}) else { return nil }
        let buttons = VoiceAX.list(dialog).filter { VoiceAX.role($0) == kAXButtonRole }
        let yes = Set(["儲存","保存","存储","Save","Guardar","Enregistrer","Sichern","Speichern"].map(VoiceAX.normalized))
        let no = Set(["取消","Cancel","キャンセル","Cancelar","Annuler","Abbrechen"].map(VoiceAX.normalized))
        guard buttons.count == 2, buttons.contains(where:{VoiceAX.hasLabel($0,in:no)}),
              VoiceAX.descend(dialog,limit:20,match:{ node in
                  VoiceAX.role(node) == kAXStaticTextRole && [kAXValueAttribute,kAXDescriptionAttribute,kAXTitleAttribute].contains { key in
                      (VoiceAX.read(node,key) as? String).map(isRecentDownloadNotice) ?? false
                  }
              }) != nil else { return nil }
        return buttons.first(where:{VoiceAX.hasLabel($0,in:yes)})
    }
    static func export(_ anchor:VoiceMessageAnchor, into folder:URL) async throws -> VoiceDownloadReceipt {
        guard AXIsProcessTrusted(), anchor.sameWindow(), anchor.sameMessage, sheet(anchor) == nil, !IsSecureEventInputEnabled() else {
            throw VoiceMessageIssue("Click the voice message again while WhatsApp is in front.")
        }
        let label = anchor.item.flatMap { VoiceAX.read($0,kAXDescriptionAttribute) as? String } ?? ""
        let download = try VoiceMessageDownload(expected:VoiceMessageStamp(label:label))
        if !nativeDownload(anchor) {
            guard let _ = try await wait(0.45,{
                guard anchor.sameWindow(), anchor.sameMessage, let hit = VoiceAX.hit(AXUIElementCreateSystemWide(),anchor.point) else { return nil as Bool? }
                var pid = pid_t(0)
                return AXUIElementGetPid(hit,&pid) == .success && pid == anchor.app.processIdentifier ? true : nil
            }), let action = try await revealDownloadAction(anchor), anchor.isFront, anchor.sameMessage else {
                throw VoiceMessageIssue("WhatsApp did not offer Save to Downloads for this message.")
            }
            try Task.checkCancellation()
            guard VoiceAX.press(action) else { throw VoiceMessageIssue("WhatsApp could not export this voice message.") }
        }
        // Only the explicit recent-download alert opened by this specific
        // export may be confirmed. A cached voice never opens WhatsApp's menu.
        let confirmation = Task { @MainActor in
            if let button = try? await wait(3,{repeatDownloadButton(anchor)}), !Task.isCancelled { _ = VoiceAX.press(button) }
        }
        defer { confirmation.cancel() }
        // Once WhatsApp has been asked to write the file, finish reclaiming that
        // specific file even if the user turns automatic translation off.
        let pickup = Task { try await download.collect(into:folder) }
        let result = try await pickup.value
        try Task.checkCancellation()
        return result
    }

}

@MainActor private final class VoicePickPanel: NSPanel { override var canBecomeKey: Bool { true } }
@MainActor private final class VoicePickView: NSView {
    let picked: (CGPoint?) -> Void
    init(_ frame: NSRect, picked: @escaping (CGPoint?) -> Void) { self.picked = picked; super.init(frame:frame) }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.crosshair) }
    override func mouseDown(with event: NSEvent) { } // Consume the click, including on Play.
    override func mouseUp(with event: NSEvent) { picked(event.cgEvent?.location) }
    override func rightMouseDown(with event: NSEvent) { picked(nil) }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { picked(nil) } }
}

@MainActor final class WhatsAppVoiceButton {
    nonisolated static let whatsApp = "net.whatsapp.WhatsApp"
    private let bundleID: String
    private let selected: (VoiceMessageAnchor) -> Void
    private let problem: (String) -> Void
    private var watch: Timer?
    private var badge: NSPanel?
    private var picker: NSPanel?
    private var candidate: VoiceMessageAnchor?
    private var lastPoint: CGPoint?
    var busy = false { didSet { if busy { clearBadge() } } }
    var selecting:Bool { picker != nil }

    init(bundleID: String = "net.whatsapp.WhatsApp", selected: @escaping (VoiceMessageAnchor) -> Void, problem: @escaping (String) -> Void) {
        self.bundleID = bundleID; self.selected = selected; self.problem = problem
    }
    func start() {
        guard watch == nil else { return }
        let t = Timer(timeInterval:0.22,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.hover() } }
        watch = t; RunLoop.main.add(t,forMode:.common)
    }
    func stop() { watch?.invalidate(); watch = nil; clearBadge(); picker?.orderOut(nil); picker = nil }
    private func clearBadge() { badge?.orderOut(nil); candidate = nil; lastPoint = nil }
    private func hover() {
        guard !busy, picker == nil, let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == bundleID, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let p = CGEvent(source:nil)?.location else { if candidate != nil { clearBadge() }; return }
        let mouse = NSEvent.mouseLocation
        if let badge, badge.isVisible, badge.frame.insetBy(dx:-4,dy:-4).contains(mouse), candidate?.sameWindow() == true { return }
        if let lastPoint, abs(p.x-lastPoint.x)+abs(p.y-lastPoint.y)<2, candidate?.sameWindow() != false { return }
        lastPoint = p
        guard let anchor = VoiceMessageAnchor.at(p,in:front,explicit:false), let frame = anchor.visibleFrame() else {
            badge?.orderOut(nil); candidate = nil; return
        }
        candidate = anchor
        if badge == nil {
            let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:52,height:26),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.level = .floating; panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false; panel.hasShadow = true
            let button = NSButton(title:RelayUI.text("Translate"),target:self,action:#selector(pressBadge))
            button.bezelStyle = .rounded; button.controlSize = .small; button.font = .systemFont(ofSize:12,weight:.semibold)
            button.setAccessibilityLabel(RelayUI.text("Translate this voice message"))
            let width = max(44,button.fittingSize.width+3)
            panel.setContentSize(NSSize(width:width,height:26)); button.frame = NSRect(x:0,y:0,width:width,height:26)
            panel.contentView = button; badge = panel
        }
        guard let badge, let screen = NSScreen.screens.first(where:{ $0.frame.intersects(frame) }) else { return }
        let w = badge.frame.width
        // Place the button on the near edge of the bubble so there is no hover gap.
        let edge = frame.width < 55 ? frame.maxX+1 : frame.maxX-w/2
        let x = max(screen.visibleFrame.minX,min(edge,screen.visibleFrame.maxX-w))
        let y = min(screen.visibleFrame.maxY-26,max(frame.midY-13,screen.visibleFrame.minY))
        badge.setFrameOrigin(NSPoint(x:x,y:y)); badge.orderFrontRegardless()
    }
    @objc private func pressBadge() {
        guard let target = candidate, target.sameWindow() else { clearBadge(); return }
        clearBadge(); selected(target)
    }

    func pick() {
        guard !busy, picker == nil else { return }
        guard AXIsProcessTrusted() else { problem("Allow Dictation Relay in Accessibility to select a WhatsApp message."); return }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier:bundleID).first,
              !app.isTerminated else { problem("Open a WhatsApp chat with a voice message first."); return }
        clearBadge()
        app.activate(options:[.activateIgnoringOtherApps])
        Task { [weak self] in
            for _ in 0..<15 {
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
                try? await Task.sleep(nanoseconds:60_000_000)
            }
            guard let self, !busy, picker == nil,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return }
            let root = AXUIElementCreateApplication(app.processIdentifier)
            guard let w = VoiceAX.element(root,kAXFocusedWindowAttribute), let rect = VoiceAX.frame(w), VoiceAX.list(w,"AXSheets").isEmpty else {
                problem("Open a WhatsApp chat with a voice message first."); return
            }
            let frame = VoiceAX.cocoa(rect)
            let panel = VoicePickPanel(contentRect:frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            panel.isOpaque = false; panel.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.035)
            panel.hidesOnDeactivate = false; panel.level = .floating; panel.isReleasedWhenClosed = false
            let view = VoicePickView(NSRect(origin:.zero,size:frame.size)) { [weak self] point in
                guard let self else { return }
                self.picker?.orderOut(nil); self.picker = nil
                guard let point else { return }
                Task { @MainActor in
                    await Task.yield()
                    guard let anchor = VoiceMessageAnchor.at(point,in:app,explicit:true) else {
                        self.problem("Click the voice message again while WhatsApp is in front."); return
                    }
                    self.selected(anchor)
                }
            }
            let title = NSTextField(labelWithString:RelayUI.text("Click a voice message to translate · Esc to cancel"))
            title.font = .systemFont(ofSize:13,weight:.semibold); title.textColor = .labelColor; title.drawsBackground = true
            title.backgroundColor = .windowBackgroundColor; title.alignment = .center; title.sizeToFit()
            title.frame = NSRect(x:max(0,(frame.width-title.frame.width-24)/2),y:frame.height-33,width:title.frame.width+24,height:24)
            view.addSubview(title); panel.contentView = view; self.picker = panel
            panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(view)
        }
    }
}
