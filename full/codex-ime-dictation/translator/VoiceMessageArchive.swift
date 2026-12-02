import AppKit
import CryptoKit
import Darwin

struct VoiceArchiveContact {
    let sender: String?
    let chat: String
    let outgoing: Bool
    var conversationID: String? = nil
    var ambiguousTitle = false
    var legacyChat: String? = nil

    var conversationOwner: String? {
        guard !Self.clean(chat).isEmpty else { return nil }
        if let conversationID, !conversationID.isEmpty { return VoiceMessageArchive.key(["whatsapp-conversation-id",conversationID]) }
        guard !ambiguousTitle else { return nil }
        return VoiceMessageArchive.key(["whatsapp-conversation-title",Self.clean(chat)])
    }

    static func clean(_ value: String) -> String {
        value.components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    static func sender(in label: String) -> String? {
        let pieces = clean(label).components(separatedBy: CharacterSet(charactersIn: ",，、"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let clock = #"(?i)^(?:(?:上午|下午|中午|晚上|早上|凌晨|午前|午後|am|pm)\s*)?\d{1,2}[:：]\d{2}(?:\s*(?:am|pm|午前|午後))?$"#
        let status = Set(["read","played","delivered","sent","forwarded","unread","unplayed","not played",
                          "已讀","已读","已播放","未播放","已送達","已送达","已傳送","已转发","已轉寄","未讀","未读","已編輯"])
        if let t = pieces.lastIndex(where: { $0.range(of: clock, options: .regularExpression) != nil }) {
            let parts = pieces.dropFirst(t+1).filter { !$0.isEmpty && !status.contains($0.lowercased()) }
            if !parts.isEmpty {
                let name = parts.joined(separator: ", ")
                if name.count <= 160 { return name }
            }
        }
        // A few localizations put "from NAME" in its own field, before the time.
        for piece in pieces {
            for prefix in ["from ", "來自", "来自", "寄件人：", "寄件人:"] where piece.lowercased().hasPrefix(prefix) {
                let name = clean(String(piece.dropFirst(prefix.count)))
                if !name.isEmpty, name.count <= 160 { return name }
            }
        }
        return nil
    }

    // Beta 10 treated some playback-state strings as sender names. Reproduce
    // its key only to match existing receipts; these fields never name a new folder.
    var legacyOwner: String {
        if outgoing { return VoiceMessageArchive.key(["outgoing"]) }
        if let sender { return VoiceMessageArchive.key(["sender", Self.clean(sender)]) }
        return VoiceMessageArchive.key(["unidentified", Self.clean(legacyChat ?? chat)])
    }

    var legacyFolderName: String {
        if outgoing { return RelayUI.text("My voice messages") }
        if let sender { return sender }
        let unknown = RelayUI.text("Unidentified sender")
        let oldTitle = legacyChat ?? chat
        return oldTitle.isEmpty ? unknown : unknown + " – " + oldTitle
    }
}

struct VoiceArchiveMessage {
    let contact: VoiceArchiveContact
    let locators: [String]
    let legacyLocators: [String]
    let day: Date?
    let sessionKey: String

    init(contact: VoiceArchiveContact, label: String, day: Date?, previous: String?, following: String?,
         occurrence: Int, olderNeighbor:String? = nil, newerNeighbor:String? = nil, stableID: String? = nil) {
        self.contact = contact
        self.day = day
        let status = Set(["played","unplayed","not played","read","unread","delivered","sent","已經聽咗","未聽","未聽過","已播放","未播放","已讀","已读","未讀","未读","已送達","已送达"])
        let fields = VoiceArchiveContact.clean(label).components(separatedBy:CharacterSet(charactersIn:",，、"))
            .map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
            .filter { !status.contains($0.lowercased()) }
        let scope = [contact.conversationOwner ?? "", contact.outgoing ? "out" : "in", fields.joined(separator:",")]
        let context = [previous ?? "", following ?? "", String(occurrence)]
        sessionKey = VoiceMessageArchive.key(scope + context + [day.map { VoiceMessageArchive.dateString($0, format:"yyyy-MM-dd") } ?? ""])
        func keys(for scope:[String],hasChat:Bool) -> [String] {
            var keys = [String]()
            if let stableID, !stableID.isEmpty { keys.append(VoiceMessageArchive.key(["message-id"] + scope + [stableID])) }
            if hasChat {
                if let day, let previous {
                    keys.append(VoiceMessageArchive.key(["dated"] + scope + [VoiceMessageArchive.dateString(day, format:"yyyy-MM-dd"), previous, String(occurrence)]))
                }
                if occurrence == 0 {
                    for (kind,first,second) in [("around",previous,following),("earlier",olderNeighbor,previous),("later",following,newerNeighbor)] {
                        if let first, let second, first != second { keys.append(VoiceMessageArchive.key([kind] + scope + [first,second])) }
                    }
                }
            }
            return keys
        }
        locators = keys(for:scope,hasChat:contact.conversationOwner != nil)
        let oldTitle = VoiceArchiveContact.clean(contact.legacyChat ?? contact.chat)
        legacyLocators = keys(for:[contact.legacyOwner,oldTitle,VoiceArchiveContact.clean(label)],hasChat:!oldTitle.isEmpty)
    }
}

/// Audio files are user-owned. The hidden index holds hashes and filenames,
/// never transcripts or adjacent messages.
struct VoiceMessageArchive {
    struct Entry: Codable, Equatable {
        let file: String
        let sentAt: Date
        let digest: String
    }
    private struct Index: Codable {
        let owner: String
        var messages: [String:Entry] = [:]
    }

    let root: URL
    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("WhatsApp Voice Messages", isDirectory: true)) {
        self.root = root
    }
    private let manager = FileManager.default

    static func key(_ fields: [String]) -> String {
        var hash = SHA256()
        for field in fields {
            let bytes = Data(field.utf8)
            hash.update(data: Data((String(bytes.count) + ":").utf8))
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    static func dateString(_ date: Date, format: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.calendar = Calendar(identifier:.gregorian)
        f.timeZone = .current
        f.dateFormat = format
        return f.string(from:date)
    }

    static func component(_ source: String) -> String {
        let invalid = CharacterSet(charactersIn:"/:\\").union(.controlCharacters).union(.newlines)
        let edge = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"."))
        let parts = source.precomposedStringWithCanonicalMapping.components(separatedBy:invalid).filter { !$0.isEmpty }
        let clean = parts.joined(separator:"-").trimmingCharacters(in:edge)
        var result = ""
        for character in clean {
            if result.utf8.count + String(character).utf8.count > 120 { break }
            result.append(character)
        }
        return result.isEmpty ? "Voice messages" : result
    }

    private func kind(at url: URL) throws -> mode_t? {
        var value = stat()
        if lstat(url.path, &value) == 0 { return value.st_mode & S_IFMT }
        if errno == ENOENT { return nil }
        throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)
    }

    @discardableResult func prepareRoot() throws -> URL {
        if mkdir(root.path,0o700) != 0, errno != EEXIST { throw VoiceMessageIssue("The voice message folder could not be opened.") }
        guard try kind(at:root) == S_IFDIR else { throw VoiceMessageIssue("The voice message folder could not be opened.") }
        // A pre-upgrade sender might literally have been named "Conversations".
        let candidates = ["Conversations","WhatsApp Conversations"].map { root.appendingPathComponent($0,isDirectory:true) }
        let marker = ".relay-conversations"
        for folder in candidates {
            if try kind(at:folder) == S_IFDIR, try kind(at:folder.appendingPathComponent(marker)) == S_IFREG { return folder }
        }
        for folder in candidates {
            if mkdir(folder.path,0o700) != 0 {
                guard errno == EEXIST, try kind(at:folder) == S_IFDIR,
                      try manager.contentsOfDirectory(atPath:folder.path).allSatisfy({ $0 == ".DS_Store" || $0 == marker }) else { continue }
            }
            let flag = folder.appendingPathComponent(marker)
            let fd = open(flag.path,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
            if fd >= 0 { close(fd); return folder }
            if errno == EEXIST, try kind(at:flag) == S_IFREG { return folder }
        }
        throw VoiceMessageIssue("The voice message folder could not be opened.")
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try prepareRoot()
        let descriptor = open(root.appendingPathComponent(".relay-lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw VoiceMessageIssue("The voice message folder could not be opened.") }
        defer { close(descriptor) }
        var attributes = stat()
        guard fstat(descriptor,&attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
              attributes.st_uid == getuid(), flock(descriptor,LOCK_EX) == 0 else {
            throw VoiceMessageIssue("The voice message folder could not be opened.")
        }
        defer { _ = flock(descriptor,LOCK_UN) }
        return try body()
    }

    private func write(_ index: Index, in folder: URL) throws {
        let data = try JSONEncoder().encode(index)
        try data.write(to:folder.appendingPathComponent(".relay-index.json"),options:.atomic)
    }

    private func directory(in base:URL, title:String, owner:String, create:Bool, findByOwner:Bool = false) throws -> (URL,Index)? {
        let name = Self.component(title)
        var free:URL?
        for suffix in ["", " (" + owner.prefix(12) + ")", " (" + owner + ")"] {
            let url = base.appendingPathComponent(name + suffix,isDirectory:true)
            if let type = try kind(at:url) {
                guard type == S_IFDIR else { continue }
                let file = url.appendingPathComponent(".relay-index.json")
                guard try kind(at:file) == S_IFREG else { continue }
                let index = try JSONDecoder().decode(Index.self,from:Data(contentsOf:file))
                if index.owner == owner { return (url,index) }
            } else if free == nil { free = url }
        }
        if findByOwner {
            for url in try manager.contentsOfDirectory(at:base,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) {
                let file = url.appendingPathComponent(".relay-index.json")
                guard try kind(at:url) == S_IFDIR, try kind(at:file) == S_IFREG,
                      let index = try? JSONDecoder().decode(Index.self,from:Data(contentsOf:file)),index.owner == owner else {continue}
                return (url,index)
            }
        }
        guard create else { return nil }
        guard let free else { throw VoiceMessageIssue("The voice message folder could not be opened.") }
        try manager.createDirectory(at:free,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let index = Index(owner:owner)
        try write(index,in:free)
        return (free,index)
    }

    private func digest(_ url:URL) throws -> String {
        guard try kind(at:url) == S_IFREG else { throw VoiceMessageIssue("The archived audio could not be read.") }
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let bytes = try handle.read(upToCount:256*1024), !bytes.isEmpty { hash.update(data:bytes) }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    private func verified(_ keys:[String], in directory:(URL,Index), on day:Date?) throws -> (VoiceDownloadReceipt,Entry)? {
        let (folder,index) = directory
        let entries = keys.compactMap { index.messages[$0] }
        guard let entry = entries.first, !entry.file.isEmpty, entries.allSatisfy({$0 == entry}),
              day.map({Calendar.current.isDate($0,inSameDayAs:entry.sentAt)}) ?? true,
              entry.file == (entry.file as NSString).lastPathComponent, !entry.file.hasPrefix(".") else {return nil}
        let url = folder.appendingPathComponent(entry.file)
        guard try kind(at:url) == S_IFREG, try digest(url) == entry.digest else {return nil}
        return (VoiceDownloadReceipt(url:url,messageDate:entry.sentAt),entry)
    }

    func cached(_ message:VoiceArchiveMessage) throws -> VoiceDownloadReceipt? {
        guard let owner = message.contact.conversationOwner, try kind(at:root) == S_IFDIR else {return nil}
        return try locked {
            let conversations = try prepareRoot()
            try migrateConversationHistory(message.contact,owner:owner)
            guard !message.locators.isEmpty else {return nil}
            let destination = try directory(in:conversations,title:message.contact.chat,owner:owner,create:false,findByOwner:message.contact.conversationID != nil)
            let aliases = message.contact.ambiguousTitle ? [] : message.legacyLocators.map { "v10-" + $0 }
            let current = try destination.flatMap { try verified(message.locators + aliases,in:$0,on:message.day)?.0 }
            // Old indexes have no per-conversation identifier. Migrate only a
            // checked recording whose legacy chat-and-message hashes match.
            guard !message.contact.ambiguousTitle,
                  let old = try directory(in:root,title:message.contact.legacyFolderName,owner:message.contact.legacyOwner,create:false),
                  let (original,entry) = try verified(message.legacyLocators,in:old,on:message.day) else {return current}
            let stored:VoiceDownloadReceipt
            if let current {
                guard current.messageDate == original.messageDate, try digest(current.url) == entry.digest else {return current}
                stored = current
            } else {
                stored = try storeLocked(original,for:message,content:entry.digest,owner:owner)
            }
            try retireLegacy(old,original:original,entry:entry,checkedKeys:message.legacyLocators,archived:stored)
            return stored
        }
    }

    // Beta 10's unidentified-sender directory was already owned by a hash of the
    // full chat title. All its verified entries can therefore move together.
    private func migrateConversationHistory(_ contact:VoiceArchiveContact,owner:String) throws {
        let raw = VoiceArchiveContact.clean(contact.legacyChat ?? contact.chat)
        guard !raw.isEmpty, !contact.ambiguousTitle else {return}
        let oldOwner = Self.key(["unidentified",raw])
        let candidates = try manager.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        let blank = VoiceArchiveMessage(contact:contact,label:"",day:nil,previous:nil,following:nil,occurrence:0)
        for folder in candidates {
            let file = folder.appendingPathComponent(".relay-index.json")
            guard try kind(at:folder) == S_IFDIR, try kind(at:file) == S_IFREG,
                  var index = try? JSONDecoder().decode(Index.self,from:Data(contentsOf:file)), index.owner == oldOwner else {continue}
            let grouped = Dictionary(grouping:index.messages.filter { !$0.value.file.isEmpty },by:{ $0.value.file })
            for items in grouped.values {
                let keys = items.map(\.key)
                guard let (source,entry) = try verified(keys,in:(folder,index),on:nil) else {continue}
                let archived = try storeLocked(source,for:blank,content:entry.digest,owner:owner,additionalLocators:keys.map { "v10-" + $0 })
                index = try retireLegacy((folder,index),original:source,entry:entry,checkedKeys:keys,archived:archived)
            }
        }
    }

    @discardableResult private func retireLegacy(_ old:(URL,Index),original:VoiceDownloadReceipt,entry:Entry,checkedKeys:[String],archived:VoiceDownloadReceipt) throws -> Index {
        var index = old.1
        for key in checkedKeys where index.messages[key] == entry { index.messages.removeValue(forKey:key) }
        let stillUsed = index.messages.values.contains{$0.file == entry.file}
        // The new recording and index are already durable. Compare both copies
        // again before retiring the old one. A user-edited file is preserved.
        if !stillUsed, original.url != archived.url, try digest(archived.url) == entry.digest,
           try digest(original.url) == entry.digest {
            try manager.removeItem(at:original.url)
        }
        try write(index,in:old.0)
        if index.messages.isEmpty, (try? manager.contentsOfDirectory(atPath:old.0.path)) == [".relay-index.json"] {
            try manager.removeItem(at:old.0.appendingPathComponent(".relay-index.json"))
            _ = rmdir(old.0.path)
        }
        return index
    }

    func store(_ receipt:VoiceDownloadReceipt, for message:VoiceArchiveMessage) throws -> VoiceDownloadReceipt {
        guard let owner=message.contact.conversationOwner else {throw VoiceMessageIssue("The WhatsApp conversation could not be identified.")}
        let content = try digest(receipt.url)
        return try locked { try storeLocked(receipt,for:message,content:content,owner:owner) }
    }

    private func storeLocked(_ receipt:VoiceDownloadReceipt,for message:VoiceArchiveMessage,content:String,owner:String,additionalLocators:[String] = []) throws -> VoiceDownloadReceipt {
        let ext = receipt.url.pathExtension.lowercased()
        guard ["opus","ogg","oga","m4a","aac","wav","caf"].contains(ext) else {throw VoiceMessageIssue("The archived audio could not be read.")}
        guard let (folder,loaded) = try directory(in:prepareRoot(),title:message.contact.chat,owner:owner,create:true,findByOwner:message.contact.conversationID != nil) else {
            throw VoiceMessageIssue("The voice message folder could not be opened.")
        }
        var index = loaded
        let stem = Self.dateString(receipt.messageDate,format:"yyyy-MM-dd HH.mm.ss")
        var number = 0
        while true {
            let suffix = number == 0 ? "" : number == 1 ? " – " + content.prefix(10) : " – " + content.prefix(10) + "-" + String(number)
            let file = stem + suffix + "." + ext
            let target = folder.appendingPathComponent(file)
            if let type = try kind(at:target) {
                if type != S_IFREG || (try? digest(target)) != content { number += 1; continue }
            } else {
                let pending = folder.appendingPathComponent(".incoming-" + UUID().uuidString)
                defer { try? manager.removeItem(at:pending) }
                try manager.copyItem(at:receipt.url,to:pending)
                try manager.setAttributes([.posixPermissions:0o600],ofItemAtPath:pending.path)
                // Publish only a complete file and never replace a name the user owns.
                if renamex_np(pending.path,target.path,UInt32(RENAME_EXCL)) != 0 {
                    if errno == EEXIST { continue }
                    throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)
                }
            }
            let keys = message.locators + additionalLocators
            if !keys.isEmpty, message.day.map({Calendar.current.isDate($0,inSameDayAs:receipt.messageDate)}) ?? true {
                let entry = Entry(file:file,sentAt:receipt.messageDate,digest:content)
                for key in keys {
                    if let previous = index.messages[key], previous.digest != entry.digest || previous.sentAt != entry.sentAt {
                        // Once a UI fingerprint is ambiguous, never reuse it.
                        index.messages[key] = Entry(file:"",sentAt:previous.sentAt,digest:"")
                    } else { index.messages[key] = entry }
                }
                try write(index,in:folder)
            }
            return VoiceDownloadReceipt(url:target,messageDate:receipt.messageDate)
        }
    }
}

@MainActor enum WhatsAppDay {
    private static let formatter = DateFormatter()
    private static var cache = [String:Date]()

    static func parse(_ source:String,now:Date) -> Date? {
        let text = VoiceArchiveContact.clean(source).lowercased()
        guard !text.isEmpty, text.count < 55 else {return nil}
        if ["today","今天","今日","本日","heute","hoy","aujourd’hui","oggi","hoje","오늘"].contains(text) {return now}
        if ["yesterday","昨天","昨日","尋日","gestern","ayer","hier","ieri","ontem","어제"].contains(text) {
            return Calendar.current.date(byAdding:.day,value:-1,to:now)
        }
        if let found = cache[text] { return found }
        formatter.locale = Locale.current
        for style in [DateFormatter.Style.full,.long,.medium,.short] {
            formatter.dateStyle = style
            formatter.timeStyle = .none
            if let date = formatter.date(from:text) {
                if cache.count >= 48 { cache.removeAll() }
                cache[text] = date
                return date
            }
        }
        return nil
    }
}

@MainActor extension VoiceMessageAnchor {
    func archiveMessage(now:Date = Date()) -> VoiceArchiveMessage {
        let header = conversationHeader ?? VoiceAX.descend(window,limit:500) { VoiceAX.read($0,kAXIdentifierAttribute) as? String == "NavigationBar_HeaderViewButton" }
        let oldTitle = header.map { VoiceArchiveContact.clean(VoiceAX.read($0,kAXDescriptionAttribute) as? String ?? "") } ?? ""
        let sidebar = VoiceAX.descend(window,limit:500) { VoiceAX.read($0,kAXIdentifierAttribute) as? String == "ChatListView_TableView" }
        let selectedRows = sidebar.map { VoiceAX.list($0,kAXSelectedChildrenAttribute) } ?? []
        let selected = selectedRows.count == 1 ? selectedRows[0] : nil
        let selectedTitle = selected.map { VoiceArchiveContact.clean(VoiceAX.read($0,kAXDescriptionAttribute) as? String ?? "") } ?? ""
        let title = Self.conversationTitle(header:oldTitle,selection:selectedTitle)
        let siblings = sidebar.map { VoiceAX.list($0) } ?? []
        let duplicate = !title.isEmpty && siblings.filter { row in
            // Catalyst exposes each sidebar row and its static-text mirror as siblings.
            guard VoiceAX.role(row) != kAXStaticTextRole else { return false }
            return VoiceArchiveContact.clean(VoiceAX.read(row,kAXDescriptionAttribute) as? String ?? "") == title
        }.count > 1
        // A generic Catalyst cell identifier describes the UI, not a chat. Only
        // accept explicit contact URLs and actual conversation UUIDs as IDs.
        let nativeID = selected.flatMap { row -> String? in
            for key in ["AXDOMIdentifier",kAXIdentifierAttribute] {
                if let s = VoiceAX.read(row,key) as? String, let id = UUID(uuidString:s) { return id.uuidString }
            }
            if let url = VoiceAX.read(row,kAXURLAttribute) as? URL, url.host?.lowercased() == "wa.me" {
                let phone = url.lastPathComponent
                if phone.range(of:#"^[0-9]{7,15}$"#,options:.regularExpression) != nil { return "phone-" + phone }
            }
            return nil
        }
        func contact(sender:String?,outgoing:Bool) -> VoiceArchiveContact {
            .init(sender:sender,chat:title,outgoing:outgoing,conversationID:nativeID,
                  ambiguousTitle:duplicate || selectedRows.count > 1,legacyChat:oldTitle)
        }
        guard let cell = item, sameMessage,
              let table = VoiceAX.ancestors(cell,count:12).first(where:{ VoiceAX.read($0,kAXIdentifierAttribute) as? String == "ChatMessagesTableView" }),
              let label = VoiceAX.read(cell,kAXDescriptionAttribute) as? String, VoiceAX.isAudioCell(cell,label:label) else {
            return VoiceArchiveMessage(contact:contact(sender:nil,outgoing:false),label:"",day:nil,previous:nil,following:nil,occurrence:0)
        }
        var outgoing = false
        if let frame = VoiceAX.frame(cell), let list = VoiceAX.frame(table) {
            let left = frame.minX - list.minX, right = list.maxX - frame.maxX
            outgoing = NSApplication.shared.userInterfaceLayoutDirection == .rightToLeft ? left+32 < right : right+32 < left
        }
        let contact = contact(sender:VoiceArchiveContact.sender(in:label),outgoing:outgoing)
        let rows = VoiceAX.list(table).compactMap { element in VoiceAX.frame(element).map { (element,$0.midY) } }.sorted { $0.1 < $1.1 }.map { $0.0 }
        guard let selected = rows.firstIndex(where:{CFEqual($0,cell)}) else {
            return .init(contact:contact,label:label,day:nil,previous:nil,following:nil,occurrence:0)
        }
        let before = rows.prefix(selected).reversed()
        let heading = before.first(where:{VoiceAX.role($0) == kAXHeadingRole})
        var day:Date?
        if let heading {
            let words = ([heading] + VoiceAX.list(heading)).flatMap { node in
                [kAXValueAttribute,kAXDescriptionAttribute,kAXTitleAttribute].compactMap { VoiceAX.read(node,$0) as? String }
            }
            day = words.lazy.compactMap { WhatsAppDay.parse($0,now:now) }.first
        }
        func neighbors(_ sequence:[AXUIElement]) -> (keys:[String], repeats:Int) {
            var keys = [String](), repeats = 0
            for node in sequence {
                if VoiceAX.role(node) == kAXHeadingRole { break }
                guard VoiceAX.read(node,kAXIdentifierAttribute) as? String == "WAMessageBubbleTableViewCell",
                      let other = VoiceAX.read(node,kAXDescriptionAttribute) as? String, !other.isEmpty else { continue }
                if other == label && keys.isEmpty { repeats += 1; continue }
                keys.append(VoiceMessageArchive.key([VoiceArchiveContact.clean(other)]))
                if keys.count == 2 {break}
            }
            return (keys,repeats)
        }
        let older = neighbors(Array(before.prefix(16)))
        let newer = neighbors(Array(rows.dropFirst(selected+1).prefix(16)))
        var prior = older.keys.first
        if prior == nil && heading != nil && day != nil { prior = "start-of-day" }
        let domID = VoiceAX.read(cell,"AXDOMIdentifier") as? String
        let stableID = domID.flatMap { UUID(uuidString:$0) != nil ? $0 : nil }
        return .init(contact:contact,label:label,day:day,previous:prior,following:newer.keys.first,
                     occurrence:older.repeats,olderNeighbor:older.keys.dropFirst().first,
                     newerNeighbor:newer.keys.dropFirst().first,stableID:stableID)
    }

    static func conversationTitle(header:String,selection:String) -> String {
        let generic = ["chats","whatsapp","chat info","contact info","group info","對話資料","聯絡人資料","群組資料","聊天信息","联系人信息"]
        let head = generic.contains(header.lowercased()) ? "" : header
        if selection.isEmpty { return head }
        if head.isEmpty || head == selection { return selection }
        // During a chat switch WhatsApp updates the sidebar and header separately.
        // Defer rather than file the old bubble in the newly selected chat.
        if [", ","，","\n"," · "].contains(where:{head.hasPrefix(selection + $0)}) {return selection}
        return ""
    }
}
