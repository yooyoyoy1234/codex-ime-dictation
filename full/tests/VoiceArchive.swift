import Foundation
import CryptoKit

// All contacts, timestamps and bytes in this test are synthetic.
@main enum VoiceArchiveTest {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let sandbox = try VoiceMessageWorkspace()
        defer { withExtendedLifetime(sandbox) {} }
        let archive = VoiceMessageArchive(root:sandbox.folder.appendingPathComponent("archive",isDirectory:true))
        let alice = VoiceArchiveContact(sender:"Alice",chat:"Group chat",outgoing:false)
        let base = try archive.prepareRoot()
        let bob = VoiceArchiveContact(sender:"Bob",chat:"Group chat",outgoing:false)
        let sent = Date(timeIntervalSince1970:1_796_170_000)
        func note(_ contact:VoiceArchiveContact, _ label:String, occurrence:Int=0) -> VoiceArchiveMessage {
            .init(contact:contact,label:label,day:sent,previous:"previous hash",following:"following hash",occurrence:occurrence)
        }
        func file(_ name:String,_ bytes:String) throws -> VoiceDownloadReceipt {
            let url = sandbox.folder.appendingPathComponent(name).appendingPathExtension("opus")
            try Data(bytes.utf8).write(to:url)
            return .init(url:url,messageDate:sent)
        }
        let a = try file("A","recording one"), b = try file("B","recording two")
        let original = note(alice,"voice, 30 sec, 13:44")
        let first = try archive.store(a,for:original)
        let repeated = try archive.store(a,for:original)
        let restored = try VoiceMessageArchive(root:archive.root).cached(original)
        precondition(first.url == repeated.url && restored?.url == first.url)
        precondition(first.url.deletingLastPathComponent().lastPathComponent == "Group chat")
        let fileMode = try fm.attributesOfItem(atPath:first.url.path)[.posixPermissions] as? NSNumber
        precondition(fileMode?.intValue == 0o600)

        let other = try archive.store(a,for:note(bob,"voice, 30 sec, 13:44, Bob"))
        let selfGroup = VoiceArchiveContact(sender:nil,chat:"Group chat",outgoing:true)
        let groupReply = try archive.store(a,for:note(selfGroup,"voice, 30 sec, 13:44"))
        precondition(other.url == first.url && groupReply.url == first.url)
        let sameSecond = try archive.store(b,for:note(alice,"voice, 30 sec, 13:44",occurrence:1))
        precondition(sameSecond.url != first.url)
        let retained = try Data(contentsOf:first.url)
        precondition(retained == Data("recording one".utf8))
        let directAlice = VoiceArchiveContact(sender:"已經聽咗",chat:"Alice",outgoing:false)
        let aliceNote = note(directAlice,"voice, 30 sec, 13:44, 已經聽咗")
        let direct = try archive.store(a,for:aliceNote)
        let directReply = try archive.store(b,for:note(.init(sender:nil,chat:"Alice",outgoing:true),"voice, 30 sec, 13:44"))
        let directBob = try archive.store(a,for:note(.init(sender:"已經聽咗",chat:"Bob",outgoing:false),"voice, 30 sec, 13:44"))
        precondition(direct.url.deletingLastPathComponent().lastPathComponent == "Alice")
        precondition(directReply.url.deletingLastPathComponent() == direct.url.deletingLastPathComponent())
        precondition(directBob.url.deletingLastPathComponent().lastPathComponent == "Bob" && [first.url,direct.url].allSatisfy{$0 != directBob.url})
        let changedPlaybackStatus = try archive.cached(note(directAlice,"voice, 30 sec, 13:44, 未聽"))
        precondition(changedPlaybackStatus?.url == direct.url)
        precondition(!fm.fileExists(atPath:base.appendingPathComponent("已經聽咗").path))
        let wrongChat = try archive.cached(note(.init(sender:"Alice",chat:"Another group",outgoing:false),"voice, 30 sec, 13:44"))
        precondition(wrongChat == nil)

        let unsafe = try archive.store(b,for:note(.init(sender:nil,chat:"../Al/ice:2026",outgoing:false),"one"))
        precondition(unsafe.url.deletingLastPathComponent().deletingLastPathComponent() == base)
        let c1 = try archive.store(a,for:note(.init(sender:nil,chat:"A/B",outgoing:false),"one"))
        let c2 = try archive.store(a,for:note(.init(sender:nil,chat:"A:B",outgoing:false),"two"))
        precondition(c1.url.deletingLastPathComponent() != c2.url.deletingLastPathComponent())
        let one = VoiceArchiveContact(sender:nil,chat:"Same",outgoing:false,conversationID:"one",ambiguousTitle:true)
        let two = VoiceArchiveContact(sender:nil,chat:"Same",outgoing:false,conversationID:"two",ambiguousTitle:true)
        let oneFile = try archive.store(a,for:note(one,"one"))
        let twoFile = try archive.store(b,for:note(two,"two"))
        precondition(oneFile.url.deletingLastPathComponent() != twoFile.url.deletingLastPathComponent())
        let renamed = try archive.store(a,for:note(.init(sender:nil,chat:"New title",outgoing:false,conversationID:"one"),"three"))
        precondition(renamed.url.deletingLastPathComponent().standardizedFileURL.path == oneFile.url.deletingLastPathComponent().standardizedFileURL.path)
        for unknown in [VoiceArchiveContact(sender:nil,chat:"Same",outgoing:false,ambiguousTitle:true),.init(sender:"Me",chat:"",outgoing:true)] {
            do { _ = try archive.store(b,for:note(unknown,"blocked"));preconditionFailure("Unresolved conversation accepted") }
            catch let error as VoiceMessageIssue {precondition(error.key == "The WhatsApp conversation could not be identified.")}
        }
        let outside = sandbox.folder.appendingPathComponent("not-an-archive")
        try fm.createDirectory(at:outside,withIntermediateDirectories:false)
        try fm.createSymbolicLink(at:base.appendingPathComponent("Eve"),withDestinationURL:outside)
        let eve = try archive.store(b,for:note(.init(sender:nil,chat:"Eve",outgoing:false),"one"))
        let outsideFiles = try fm.contentsOfDirectory(atPath:outside.path)
        precondition(eve.url.deletingLastPathComponent().lastPathComponent != "Eve" && outsideFiles.isEmpty)

        try await withThrowingTaskGroup(of:URL.self) { group in
            for _ in 0..<8 { group.addTask { try archive.store(a,for:original).url } }
            for try await saved in group { precondition(saved==first.url) }
        }
        let names = try fm.contentsOfDirectory(atPath:first.url.deletingLastPathComponent().path)
        precondition(names.filter{ !$0.hasPrefix(".") }.count == 2 && names.allSatisfy{!$0.hasPrefix(".incoming-")})

        // A corrupt, replaced or removed recording must be recovered from the selected voice.
        try Data("user replacement".utf8).write(to:first.url)
        let stale = try archive.cached(original)
        precondition(stale == nil)
        let recovered = try archive.store(a,for:original)
        let preserved = try Data(contentsOf:first.url)
        precondition(recovered.url != first.url && preserved == Data("user replacement".utf8))
        let repairedIndex = try archive.cached(original)
        precondition(repairedIndex?.url == recovered.url)

        let conflict = note(bob,"same public label")
        _ = try archive.store(a,for:conflict)
        _ = try archive.store(b,for:conflict)
        let ambiguous = try archive.cached(conflict)
        precondition(ambiguous == nil)
        let bare = VoiceArchiveMessage(contact:bob,label:"undated",day:nil,previous:nil,following:nil,occurrence:0)
        precondition(bare.locators.isEmpty)
        precondition(VoiceArchiveContact.sender(in:"語音訊息, 持續時間：30秒, 下午1:44, 阿明") == "阿明")
        precondition(VoiceArchiveContact.sender(in:"Voice message, 3 seconds, 13:44, Lee, Ann, Played") == "Lee, Ann")
        precondition(VoiceArchiveContact.sender(in:"Voice message, 3 seconds, 13:44, Played") == nil)
        precondition(WhatsAppVoiceExport.isRecentDownloadNotice("‎此音訊最近已儲存到「下載項目」資料夾。要再次儲存嗎？"))
        precondition(!WhatsAppVoiceExport.isRecentDownloadNotice("Replace the existing file in Downloads?"))
        // Model Beta 10's shared playback-state folder and a chat-scoped folder.
        struct OldIndex: Codable { let owner:String; let messages:[String:VoiceMessageArchive.Entry] }
        func oldFolder(_ contact:VoiceArchiveContact,_ notes:[(VoiceArchiveMessage,String,VoiceDownloadReceipt)]) throws -> URL {
            let folder=archive.root.appendingPathComponent(contact.legacyFolderName,isDirectory:true)
            try fm.createDirectory(at:folder,withIntermediateDirectories:false)
            var messages=[String:VoiceMessageArchive.Entry]()
            for (message,name,receipt) in notes {
                let data=try Data(contentsOf:receipt.url)
                try data.write(to:folder.appendingPathComponent(name))
                let digest=SHA256.hash(data:data).map {String(format:"%02x",$0)}.joined()
                let entry=VoiceMessageArchive.Entry(file:name,sentAt:receipt.messageDate,digest:digest)
                for key in message.legacyLocators {messages[key]=entry}
            }
            try JSONEncoder().encode(OldIndex(owner:contact.legacyOwner,messages:messages)).write(to:folder.appendingPathComponent(".relay-index.json"))
            return folder
        }
        let c=VoiceArchiveContact(sender:"已經聽咗",chat:"Chat C",outgoing:false)
        let d=VoiceArchiveContact(sender:"已經聽咗",chat:"Chat D",outgoing:false)
        let cm=note(c,"voice C"),dm=note(d,"voice D")
        let legacy=try oldFolder(c,[(cm,"old-c.opus",a),(dm,"old-d.opus",b)])
        let migrated=try archive.cached(cm)
        precondition(migrated?.url.deletingLastPathComponent().lastPathComponent == "Chat C")
        precondition(!fm.fileExists(atPath:legacy.appendingPathComponent("old-c.opus").path) && fm.fileExists(atPath:legacy.appendingPathComponent("old-d.opus").path))
        try Data("edited".utf8).write(to:legacy.appendingPathComponent("old-d.opus"))
        let edited=try archive.cached(dm)
        precondition(edited == nil && fm.fileExists(atPath:legacy.appendingPathComponent("old-d.opus").path))
        let unknown=VoiceArchiveContact(sender:nil,chat:"Group legacy",outgoing:false)
        let g1=note(unknown,"voice one"),g2=note(unknown,"voice two")
        let chatLegacy=try oldFolder(unknown,[(g1,"one.opus",a),(g2,"two.opus",b)])
        let moved1=try archive.cached(g1),moved2=try archive.cached(g2)
        precondition(moved1 != nil && moved2 != nil && moved1?.url != moved2?.url)
        precondition(!fm.fileExists(atPath:chatLegacy.path))
        print("PASS conversation folders, sent replies, group members, duplicate names, playback status, safe migration, concurrent writes and path safety")
    }
}
