import AppKit
import Carbon

struct IncomingVoiceRow {
    struct ID: Hashable { let chat:Int; let signature:Int; let occurrence:Int }
    let id:ID
    let receivedVoice:Bool
    let minute:Int?
    let day:Date?
    let unread:Bool
}

/// The initial view is a baseline. An append must overlap the previous tail.
/// Unread and dated rows also allow delivery when opening a different chat.
struct IncomingVoiceTimeline {
    private var previous = [Int:[IncomingVoiceRow.ID]]()
    private var chatOrder = [Int]()
    private var handled = Set<IncomingVoiceRow.ID>()
    private var handledOrder = [IncomingVoiceRow.ID]()
    private var lastChat:Int?
    private var baselined = false
    let since:Date

    mutating func observe(chat:Int, rows:[IncomingVoiceRow], now:Date, scrolling:Bool, calendar:Calendar = .current) -> [IncomingVoiceRow.ID] {
        // Keep the last settled view so a voice arriving mid-scroll is still new
        // when the user stops scrolling.
        if baselined && scrolling { return [] }
        let keys = rows.map(\.id)
        let prior = previous[chat]
        let opening = lastChat != chat
        lastChat = chat
        if prior == nil {
            chatOrder.append(chat)
            if chatOrder.count > 96 { previous.removeValue(forKey:chatOrder.removeFirst()) }
        }
        previous[chat] = keys
        guard baselined else { baselined = true; return [] }
        guard !scrolling, !rows.isEmpty else { return [] }
        var appendedStart = keys.count
        if let prior {
            if prior.isEmpty { appendedStart = 0 }
            else {
                let n = min(prior.count,keys.count)
                if n > 0, let overlap = (1...n).reversed().first(where:{ prior.suffix($0).elementsEqual(keys.prefix($0)) }) {
                    appendedStart = overlap
                }
            }
        }
        var candidates = [IncomingVoiceRow.ID]()
        for (i,row) in rows.enumerated() where row.receivedVoice && !handled.contains(row.id) {
            guard let clock = row.minute, clock >= 0, clock < 24*60 else { continue }
            // An unlabelled date is usable for a live append or unread divider.
            // The full native export timestamp must still pass before recognition.
            guard let latest = calendar.date(bySettingHour:clock/60,minute:clock%60,second:0,of:row.day ?? now) else { continue }
            var proposed = latest
            if row.day == nil, latest > now.addingTimeInterval(60),
               let yesterday = calendar.date(byAdding:.day,value:-1,to:latest) { proposed = yesterday }
            guard proposed.addingTimeInterval(60) > since, proposed <= now.addingTimeInterval(60) else { continue }
            let recentAppend = i >= appendedStart && abs(now.timeIntervalSince(proposed)) < 4*60
            let newView = prior == nil || prior?.contains(row.id) == false
            let independentlyDated = row.day != nil && proposed >= since
            // WhatsApp can clear the unread divider before exposing the newly
            // opened chat. Check plausible recent rows once on entry. The file's
            // full sent date, down to the second, decides whether to transcribe.
            let verifyOnEntry = opening && row.day == nil && i >= max(0,rows.count-16)
                && (calendar.isDate(since,inSameDayAs:now) || now.timeIntervalSince(proposed) < 30*60)
            guard recentAppend || (newView && (row.unread || independentlyDated || verifyOnEntry)) else { continue }
            handled.insert(row.id); handledOrder.append(row.id); candidates.append(row.id)
        }
        while handledOrder.count > 2048 { handled.remove(handledOrder.removeFirst()) }
        return candidates
    }
    mutating func seedEmpty() { baselined = true }
}

@MainActor final class IncomingVoiceMonitor {
    private struct View {
        let root:AXUIElement, window:AXUIElement, table:AXUIElement, header:AXUIElement
        let sidebar:AXUIElement?
        let pid:pid_t
    }
    private let available: () -> Bool
    private let captionCovers: (CGPoint) -> Bool
    private let deliver: (VoiceMessageAnchor,Date) -> Void
    private let defaults:UserDefaults
    private let bundleID:String
    private var source:View?
    private var timeline:IncomingVoiceTimeline?
    private var pending = [IncomingVoiceRow.ID]()
    private var inFlight:IncomingVoiceRow.ID?
    private var retries = [IncomingVoiceRow.ID:Int]()
    private var timer:Timer?
    private var scrollMonitor:Any?
    private var waitForScroll:TimeInterval = 0
    private var lastPoll:TimeInterval = 0
    private var activeChat:Int?
    private struct UnreadVoice {
        let chat:Int
        let clock:Int
        let seconds:Int?
        let observed:Date
    }
    private var previews = [Int:Int]()
    private var lastInboxPoll:TimeInterval = 0
    private var inboxReady = false
    private var unreadVoices = [UnreadVoice]()
    var enabled:Bool { timeline != nil }
    static let preference = "automaticallyTranslateIncomingWhatsApp"

    init(bundleID:String = WhatsAppVoiceButton.whatsApp, defaults:UserDefaults = .standard, available:@escaping ()->Bool, captionCovers:@escaping (CGPoint)->Bool = { _ in false }, deliver:@escaping(VoiceMessageAnchor,Date)->Void) {
        self.bundleID = bundleID; self.defaults = defaults; self.available = available; self.captionCovers = captionCovers; self.deliver = deliver
    }

    func restore() { if defaults.bool(forKey:Self.preference) { start() } }
    func setEnabled(_ value:Bool) {
        defaults.set(value,forKey:Self.preference)
        if value { start() } else { stop() }
    }
    private func start() {
        guard timer == nil else { return }
        timeline = IncomingVoiceTimeline(since:Date())
        poll()
        timeline?.seedEmpty()
        let t = Timer(timeInterval:0.65,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
        t.tolerance = 0.09; timer = t; RunLoop.main.add(t,forMode:.common)
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching:.scrollWheel) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == self.bundleID else { return }
                self.waitForScroll = ProcessInfo.processInfo.systemUptime + 0.9
            }
        }
    }
    func stop() {
        timeline = nil; timer?.invalidate(); timer = nil
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor); self.scrollMonitor = nil }
        pending.removeAll(); retries.removeAll(); inFlight = nil; source = nil; activeChat = nil; lastPoll = 0
        previews.removeAll(); unreadVoices.removeAll(); inboxReady = false; lastInboxPoll = 0
    }
    func manuallySelected(_ anchor:VoiceMessageAnchor) {
        guard let current = activeChat, let signature = anchor.signature else { return }
        // The ordinary click already services this particular pending voice.
        if pending.filter({$0.chat == current && $0.signature == signature}).count == 1 {
            pending.removeAll{$0.chat == current && $0.signature == signature}
        }
    }
    func retry(_ anchor:VoiceMessageAnchor) -> Bool {
        guard enabled, let id = inFlight, id.signature == anchor.signature, retries[id,default:0]<2 else { return false }
        retries[id,default:0] += 1
        pending.insert(id,at:0)
        waitForScroll = ProcessInfo.processInfo.systemUptime + Double(retries[id] ?? 1)
        return true
    }
    private func view(for app:NSRunningApplication) -> View? {
        let root = source?.pid == app.processIdentifier ? source!.root : AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.12)
        guard let w = VoiceAX.element(root,kAXFocusedWindowAttribute) ?? VoiceAX.list(root,kAXWindowsAttribute).first,
              VoiceAX.list(w,"AXSheets").isEmpty else { return nil }
        if let source, source.pid == app.processIdentifier, CFEqual(source.window,w),
           VoiceAX.frame(source.table) != nil, VoiceAX.frame(source.header) != nil { return source }
        func named(_ name:String) -> AXUIElement? { VoiceAX.descend(w,limit:450) { VoiceAX.read($0,kAXIdentifierAttribute) as? String == name } }
        guard let table = named("ChatMessagesTableView"), let header = named("NavigationBar_HeaderViewButton") else { source = nil; return nil }
        let result = View(root:root,window:w,table:table,header:header,sidebar:named("ChatListView_TableView"),pid:app.processIdentifier)
        source = result; return result
    }
    private static func chatKey(_ s:String) -> Int {
        s.components(separatedBy:.controlCharacters).joined().trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters)).lowercased().hashValue
    }
    private func updateInbox(_ table:AXUIElement, now:Date, uptime:TimeInterval) {
        guard uptime-lastInboxPoll > 1.1 else { return }
        lastInboxPoll = uptime
        var current = [Int:Int]()
        for entry in VoiceAX.list(table).prefix(45) where VoiceAX.role(entry) == kAXButtonRole {
            guard let name = VoiceAX.read(entry,kAXDescriptionAttribute) as? String, !name.isEmpty,
                  let preview = VoiceAX.read(entry,kAXValueAttribute) as? String, !preview.isEmpty else { continue }
            let key = Self.chatKey(name), signature = preview.hashValue
            current[key] = signature
            guard inboxReady, uptime >= waitForScroll, previews[key] != signature,
                  VoiceAX.voiceTerms.contains(where:preview.lowercased().contains) else { continue }
            let stamp = VoiceMessageStamp(label:preview)
            let wall = Calendar.current.component(.hour,from:now)*60+Calendar.current.component(.minute,from:now)
            guard let minute = stamp.minute else { continue }
            let age = (wall-minute+1440)%1440
            guard age <= 3 else { continue }
            unreadVoices.append(.init(chat:key,clock:minute,seconds:stamp.seconds,observed:now))
        }
        if !current.isEmpty { previews = current; inboxReady = true }
        unreadVoices.removeAll{now.timeIntervalSince($0.observed)>48*3600}
        if unreadVoices.count > 180 { unreadVoices.removeFirst(unreadVoices.count-180) }
    }
    private func poll() {
        guard timeline != nil, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier:bundleID).first else { return }
        let time = ProcessInfo.processInfo.systemUptime, front = app.isActive
        if !front && time-lastPoll < 2 { return }
        lastPoll = time
        guard let v = view(for:app), let bounds = VoiceAX.frame(v.table), let win = VoiceAX.frame(v.window),
              let header = VoiceAX.read(v.header,kAXDescriptionAttribute) as? String, !header.isEmpty else { return }
        let chat = Self.chatKey(header), now = Date()
        if let side = v.sidebar { updateInbox(side,now:now,uptime:time) }
        let rtl = NSApp.userInterfaceLayoutDirection == .rightToLeft
        var rows = [IncomingVoiceRow](), anchors = [IncomingVoiceRow.ID:VoiceMessageAnchor]()
        var counts = [Int:Int](), day:Date?, unread = false
        let elements = VoiceAX.list(v.table).compactMap { e -> (AXUIElement,CGRect)? in VoiceAX.frame(e).map{(e,$0)} }
            .sorted{$0.1.midY < $1.1.midY}
        for (e,rect) in elements {
            let identifier = VoiceAX.read(e,kAXIdentifierAttribute) as? String ?? ""
            if identifier != "WAMessageBubbleTableViewCell" {
                let nodes = [e] + (VoiceAX.role(e) == kAXHeadingRole ? VoiceAX.list(e) : [])
                for node in nodes {
                    for k in [kAXValueAttribute,kAXDescriptionAttribute,kAXTitleAttribute] {
                        guard let heading = VoiceAX.read(node,k) as? String else { continue }
                        if let parsed = WhatsAppDay.parse(heading,now:now) { day = parsed }
                        if ["unread","未讀","未读","未読","non lu","sin leer","ungelesen","non lett","não lid"].contains(where:heading.lowercased().contains) { unread = true }
                    }
                }
                continue
            }
            guard let label = VoiceAX.read(e,kAXDescriptionAttribute) as? String, !label.isEmpty else { continue }
            let signature = label.hashValue, order = counts[signature,default:0]; counts[signature] = order+1
            let id = IncomingVoiceRow.ID(chat:chat,signature:signature,occurrence:order)
            let left = rect.minX-bounds.minX, right = bounds.maxX-rect.maxX
            let fromOther = rtl ? right+32<left : left+32<right
            let isVoice = fromOther && VoiceAX.isAudioCell(e,label:label)
            let stamp = isVoice ? VoiceMessageStamp(label:label) : nil
            let receipt = unreadVoices.last { entry in
                guard let stamp, stamp.minute == entry.clock else { return false }
                return entry.chat == chat || (entry.seconds != nil && entry.seconds == stamp.seconds)
            }
            rows.append(.init(id:id,receivedVoice:isVoice,minute:stamp?.minute,day:day ?? receipt?.observed,unread:unread || receipt != nil))
            guard isVoice, rect.height >= 30, rect.width >= 120, let headerRect = VoiceAX.frame(v.header),
                  rect.minY >= headerRect.maxY, rect.midY < min(bounds.maxY,win.maxY)-42,
                  win.contains(CGPoint(x:rect.midX,y:rect.midY)) else { continue }
            anchors[id] = VoiceMessageAnchor(app:app,root:v.root,window:v.window,item:e,point:CGPoint(x:rect.midX,y:rect.midY),initial:rect,windowOrigin:win.origin,signature:signature)
        }
        activeChat = chat
        let candidates = timeline?.observe(chat:chat,rows:rows,now:now,scrolling:time<waitForScroll) ?? []
        pending.append(contentsOf:candidates)
        if pending.count > 128 { pending.removeFirst(pending.count-128) }
        guard front, time >= waitForScroll, available(), NSEvent.pressedMouseButtons == 0,
              NSEvent.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
              [CGEventType.keyDown,.leftMouseUp,.scrollWheel,.mouseMoved].allSatisfy({CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:$0)>0.42}),
              let index = pending.firstIndex(where:{anchors[$0] != nil}),
              let anchor = anchors[pending[index]], let since = timeline?.since,
              let item = anchor.item else { return }
        func targetsMessage(_ hit:AXUIElement?) -> Bool {
            guard let hit else { return false }
            return VoiceAX.ancestors(hit).contains(where:{ CFEqual($0,item) })
        }
        if !targetsMessage(VoiceAX.hit(AXUIElementCreateSystemWide(),anchor.point)) {
            // A nonactivating caption can make the system-wide hit nil. Check
            // the underlying WhatsApp cell before hiding the caption. Export
            // repeats a system-wide hit with captions hidden before any click.
            guard captionCovers(anchor.point), targetsMessage(VoiceAX.hit(v.root,anchor.point)) else { return }
        }
        let id = pending.remove(at:index)
        if let previous = inFlight, previous != id { retries.removeValue(forKey:previous) }
        inFlight = id
        deliver(anchor,since)
    }
}
