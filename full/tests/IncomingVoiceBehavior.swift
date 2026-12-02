import Foundation

// Compile with translator/*.swift except RelayApp.swift. All notes and times are synthetic.
@main enum IncomingVoiceTest {
    static func main() {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(secondsFromGMT:0)!
        let since = cal.date(from:DateComponents(year:2026,month:12,day:2,hour:10,minute:2,second:20))!
        let now = since.addingTimeInterval(100)
        func row(_ signature:Int, chat:Int = 1, minute:Int = 604, incoming:Bool = true, unread:Bool = false, day:Date? = nil, occurrence:Int = 0) -> IncomingVoiceRow {
            .init(id:.init(chat:chat,signature:signature,occurrence:occurrence),receivedVoice:incoming,minute:minute,day:day,unread:unread)
        }
        var timeline = IncomingVoiceTimeline(since:since)
        let old = row(7,minute:601), own = row(9,incoming:false), new = row(10), second = row(10,occurrence:1)
        precondition(timeline.observe(chat:1,rows:[old],now:since,scrolling:false,calendar:cal).isEmpty)
        precondition(timeline.observe(chat:1,rows:[old,own,new,second],now:now,scrolling:false,calendar:cal) == [new.id,second.id])
        precondition(timeline.observe(chat:1,rows:[own,new,second],now:now,scrolling:false,calendar:cal).isEmpty)
        let yesterday = cal.date(byAdding:.day,value:-1,to:now)!
        let history = row(44,chat:2,unread:true,day:yesterday)
        let recent = row(5,chat:2,unread:true)
        precondition(timeline.observe(chat:2,rows:[history,recent],now:now,scrolling:false,calendar:cal) == [recent.id])
        precondition(timeline.observe(chat:1,rows:[old,own,new,second],now:now,scrolling:true,calendar:cal).isEmpty)
        precondition(timeline.observe(chat:1,rows:[old,own,new,second],now:now,scrolling:false,calendar:cal).isEmpty)
        let duringScroll = row(18)
        precondition(timeline.observe(chat:1,rows:[old,own,new,second,duringScroll],now:now,scrolling:true,calendar:cal).isEmpty)
        precondition(timeline.observe(chat:1,rows:[old,own,new,second,duringScroll],now:now,scrolling:false,calendar:cal) == [duringScroll.id])
        let seen = row(7,chat:3,minute:580)
        precondition(timeline.observe(chat:3,rows:[seen],now:now,scrolling:false,calendar:cal).isEmpty)
        let freshDate = VoiceMessageDownload.messageDate(in:"WhatsApp Audio 2026-12-02 at 10.04.00 (1).opus",calendar:cal)
        precondition(freshDate == now)
        precondition(VoiceMessageDownload.messageDate(in:"WhatsApp Audio 2026-02-31 at 10.04.00.opus",calendar:cal) == nil)
        precondition(VoiceMessageDownload.messageDate(in:"voice-note.opus",calendar:cal) == nil)
        let hk = VoiceMessageStamp(label:"語音訊息, 持續時間：1分鐘30秒, 下午1:44, 測試")
        precondition(hk.minute == 824 && hk.seconds == 90 && hk.matchesDuration(90.2) && !hk.matchesDuration(19))
        let en = VoiceMessageStamp(label:"Voice message, 15 seconds, 10:04 AM")
        precondition(en.seconds == 15 && en.matchesClock(now,calendar:cal))
        print("Passed initial baseline, burst, duplicate, outgoing, unread chat, history, scroll, export time and duration checks.")
    }
}
