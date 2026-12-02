import AppKit
import AVFAudio

struct VoiceDownloadReceipt {
    let url: URL
    let messageDate: Date
}

/// Watches only the short interval between the selected message's public
/// Save to Downloads command and its completed export.
struct VoiceMessageDownload {
    private final class FolderAccess {
        let url:URL
        let started:Bool
        init(_ url:URL) { self.url = url; started = url.startAccessingSecurityScopedResource() }
        deinit { if started { url.stopAccessingSecurityScopedResource() } }
    }
    private let access:FolderAccess?
    private let directory: URL
    private let originalNames: Set<String>
    private let started: Date
    private let expected: VoiceMessageStamp
    static func remember(folder:URL) {
        if let bookmark = try? folder.bookmarkData(options:[.withSecurityScope],includingResourceValuesForKeys:nil,relativeTo:nil) {
            UserDefaults.standard.set(bookmark,forKey:"whatsAppDownloadsBookmark")
        }
    }

    init(directory:URL? = nil, expected:VoiceMessageStamp) throws {
        let folder = try directory ?? FileManager.default.url(for:.downloadsDirectory,in:.userDomainMask,appropriateFor:nil,create:false)
        var stale = false
        if directory == nil, let data = UserDefaults.standard.data(forKey:"whatsAppDownloadsBookmark"),
           let url = try? URL(resolvingBookmarkData:data,options:[.withSecurityScope,.withoutUI],relativeTo:nil,bookmarkDataIsStale:&stale),
           url.resolvingSymlinksInPath().standardizedFileURL == folder.resolvingSymlinksInPath().standardizedFileURL {
            access = FolderAccess(url)
            if stale { Self.remember(folder:url) }
        } else { access = nil }
        self.directory = folder
        self.expected = expected
        do { originalNames = try Self.audioNames(in:folder) }
        catch { throw VoiceMessageIssue("Allow access to Downloads to translate WhatsApp audio.") }
        started = Date()
    }

    private static func audioNames(in folder:URL) throws -> Set<String> {
        let names = try FileManager.default.contentsOfDirectory(atPath:folder.path)
        return Set(names.filter { name in
            let ext = (name as NSString).pathExtension.lowercased()
            return ["opus","ogg","m4a","aac"].contains(ext) && name.lowercased().hasPrefix("whatsapp")
        })
    }

    static func messageDate(in filename:String, calendar:Calendar = .current) -> Date? {
        // WhatsApp includes the sending date and time, including on numbered duplicate downloads.
        let pattern = #"(?i)^whatsapp[^0-9/]{1,70}([0-9]{4})-([0-9]{2})-([0-9]{2})[^0-9/]{1,18}([0-9]{2})[.:-]([0-9]{2})[.:-]([0-9]{2})(?:[ (._-]+[0-9]+\)?)?\.(?:opus|ogg|m4a|aac)$"#
        guard let groups = filename.captureGroups(pattern), groups.count == 6 else { return nil }
        let n = groups.compactMap(Int.init)
        guard n.count == 6 else { return nil }
        var gregorian = Calendar(identifier:.gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = DateComponents(year:n[0],month:n[1],day:n[2],hour:n[3],minute:n[4],second:n[5])
        guard let result = gregorian.date(from:parts),
              gregorian.dateComponents([.year,.month,.day,.hour,.minute,.second],from:result) == parts else { return nil }
        return result
    }

    static func fromWhatsApp(_ values:URLResourceValues) -> Bool {
        guard let quarantine = values.quarantineProperties else { return false }
        if let identifier = quarantine["LSQuarantineAgentBundleIdentifier"] as? String {
            return identifier.caseInsensitiveCompare("net.whatsapp.WhatsApp") == .orderedSame
        }
        guard let name = quarantine["LSQuarantineAgentName"] as? String else { return false }
        return name.components(separatedBy:.controlCharacters).joined().caseInsensitiveCompare("WhatsApp") == .orderedSame
    }

    struct FileIdentity:Equatable {
        let device: UInt64
        let inode: UInt64
        let size: Int64
        let modified: Date
        init?(_ url:URL) {
            guard let a = try? FileManager.default.attributesOfItem(atPath:url.path),
                  a[.type] as? FileAttributeType == .typeRegular,
                  let device = a[.systemNumber] as? NSNumber, let inode = a[.systemFileNumber] as? NSNumber,
                  let size = a[.size] as? NSNumber, size.int64Value > 0,
                  let modified = a[.modificationDate] as? Date else { return nil }
            self.device = device.uint64Value; self.inode = inode.uint64Value
            self.size = size.int64Value; self.modified = modified
        }
    }

    private func claim(_ source:URL, as target:URL, identity:FileIdentity) throws {
        var failure: Error?, coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt:source,options:.forMoving,error:&coordinationError) { current in
            do {
                guard FileIdentity(current) == identity, !originalNames.contains(current.lastPathComponent) else {
                    throw VoiceMessageIssue("The WhatsApp download changed before it could be opened.")
                }
                try FileManager.default.moveItem(at:current,to:target)
            } catch { failure = error }
        }
        if let failure { throw failure }
        if let coordinationError { throw coordinationError }
    }

    func collect(into folder:URL) async throws -> VoiceDownloadReceipt {
        let deadline = ProcessInfo.processInfo.systemUptime + 13
        var previous = [String:FileIdentity]()
        repeat {
            try await Task.sleep(nanoseconds:140_000_000)
            let fresh = try Self.audioNames(in:directory).subtracting(originalNames)
            var ready = [(URL,Date,FileIdentity)](), current = [String:FileIdentity]()
            for name in fresh {
                guard let date = Self.messageDate(in:name), expected.matchesClock(date) else { continue }
                let url = directory.appendingPathComponent(name)
                guard let values = try? url.resourceValues(forKeys:[.quarantinePropertiesKey,.creationDateKey,.isSymbolicLinkKey]),
                      values.isSymbolicLink == false, let created = values.creationDate, created >= started.addingTimeInterval(-1),
                      Self.fromWhatsApp(values), let identity = FileIdentity(url) else { continue }
                current[name] = identity
                guard previous[name] == identity, let audio = try? AVAudioFile(forReading:url),
                      audio.processingFormat.sampleRate > 0, audio.length > 0 else { continue }
                let duration = Double(audio.length)/audio.processingFormat.sampleRate
                guard expected.matchesDuration(duration) else { continue }
                ready.append((url,date,identity))
            }
            // A concurrent matching WhatsApp export is ambiguous. Leave both files alone.
            if ready.count == 1, current.count == 1, let (url,date,identity) = ready.first {
                let target = folder.appendingPathComponent("message").appendingPathExtension(url.pathExtension)
                try claim(url,as:target,identity:identity)
                return VoiceDownloadReceipt(url:target,messageDate:date)
            }
            previous = current
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw VoiceMessageIssue("Could not identify the selected audio in Downloads.")
    }
}

extension String {
    fileprivate static let voiceRegexCache = NSCache<NSString,NSRegularExpression>()
    func captureGroups(_ pattern:String) -> [String]? {
        let key = pattern as NSString
        let regex: NSRegularExpression
        if let stored = Self.voiceRegexCache.object(forKey:key) { regex = stored }
        else {
            guard let compiled = try? NSRegularExpression(pattern:pattern) else { return nil }
            Self.voiceRegexCache.setObject(compiled,forKey:key); regex = compiled
        }
        let ns = self as NSString
        guard let m = regex.firstMatch(in:self,range:NSRange(location:0,length:ns.length)) else { return nil }
        return (1..<m.numberOfRanges).map { m.range(at:$0).location == NSNotFound ? "" : ns.substring(with:m.range(at:$0)) }
    }
}

struct VoiceMessageStamp {
    let minute: Int?
    let seconds: Int?
    init(label:String) {
        let s = label.folding(options:[.widthInsensitive,.caseInsensitive],locale:Locale(identifier:"en_US_POSIX"))
        var clock: Int?
        let pattern = #"(?i)(上午|凌晨|早上|下午|晚上|中午|am|pm)?\s*([0-9]{1,2})[:：]([0-9]{2})\s*(am|pm|午前|午後)?"#
        // The waveform duration, when expressed as m:ss, precedes the sent time.
        let pieces = s.components(separatedBy:CharacterSet(charactersIn:",，、;\n"))
        for piece in pieces {
            guard let g = piece.captureGroups(pattern), let h = Int(g[1]), let m = Int(g[2]), h < 24, m < 60 else { continue }
            let meridian = g[0]+g[3]
            if meridian.isEmpty { clock = h*60+m }
            else {
                let pm = ["下午","晚上","中午","pm","午後"].contains(meridian)
                clock = (h%12 + (pm ? 12 : 0))*60+m
            }
        }
        minute = clock
        let mins = s.captureGroups(#"([0-9]+)\s*(?:分鐘|分钟|分間|分|minutes?\b|mins?\b|minuten\b)"#).flatMap{Int($0[0])}
        let secs = s.captureGroups(#"([0-9]+)\s*(?:秒鐘|秒钟|秒|seconds?\b|secs?\b|secondes?\b|sekunden?\b|segundos?\b)"#).flatMap{Int($0[0])}
        seconds = mins == nil && secs == nil ? nil : (mins ?? 0)*60+(secs ?? 0)
    }
    func matchesClock(_ date:Date, calendar:Calendar = .current) -> Bool {
        guard let minute else { return true }
        let m = calendar.component(.hour,from:date)*60 + calendar.component(.minute,from:date)
        return minute == m
    }
    func matchesDuration(_ duration:Double) -> Bool { seconds.map{abs(Double($0)-duration)<1.5} ?? true }
}
