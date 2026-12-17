@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing

/// MATRIX-313: a snooze or a reminder that comes due while the Mac sleeps. The
/// user can change the chat on the phone in that time.
@MainActor @Suite(.timeLimit(.minutes(1)))
struct InboxWakeTests {
    /// What the user does on the phone before the due time, with the result
    /// on every device.
    enum PhoneAction: CaseIterable {
        case archiveWithReminder, snoozeLonger, archiveSnoozed, wake

        var notes: Int {
            self == .archiveWithReminder ? 1 : 0
        }

        var placement: InboxPlacement {
            switch self {
            case .archiveWithReminder, .wake: .inbox
            case .snoozeLonger: .snoozed
            case .archiveSnoozed: .archived
            }
        }
    }

    private static let room = "!a:example.org"
    private static let other = "!b:example.org"

    private let server = InboxFakeServer()
    /// A whole second: the event stores milliseconds.
    private let due = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + 3600).rounded())

    /// A Mac whose timer waits for `due`, one second before it.
    private func macBeforeDue(reminder: Bool = false) async -> InboxFakeMac {
        let mac = InboxFakeMac(server, time: due.addingTimeInterval(-1))
        let model = mac.device.model
        let change = reminder ? model.remind(roomIds: [Self.room], at: due) : model.snooze(roomIds: [Self.room], until: due)
        #expect(await change.value)
        await mac.receive(requestedAt: due.addingTimeInterval(-30))
        await mac.timerWaits()
        return mac
    }

    private func act(_ action: PhoneAction, on phone: InboxFakeDevice) async {
        await phone.sync()
        let change = switch action {
        case .archiveWithReminder, .archiveSnoozed: phone.model.archive(roomIds: [Self.room])
        case .snoozeLonger: phone.model.snooze(roomIds: [Self.room], until: due.addingTimeInterval(86400))
        case .wake: phone.model.unsnooze(roomIds: [Self.room])
        }
        #expect(await change.value)
    }

    /// Both orders have the result of "the Mac reads first": the timer fires
    /// before the answer, or after it.
    @Test(arguments: PhoneAction.allCases, [true, false])
    func theMacReadsThePhoneBeforeTheDueTime(action: PhoneAction, timerIsFirst: Bool) async {
        let mac = await macBeforeDue(reminder: action == .archiveWithReminder)
        let phone = InboxFakeDevice(.iphone, server)
        await act(action, on: phone)
        server.writes = []

        let wake = due.addingTimeInterval(1800)
        if timerIsFirst {
            await mac.wake(at: wake)
            #expect(mac.notes.isEmpty)
            #expect(server.writes.isEmpty)
            #expect(server.unreadMarks.isEmpty)
        } else {
            mac.time = wake
        }
        await mac.answer(requestedAt: wake)
        await mac.answer(requestedAt: wake.addingTimeInterval(30))

        #expect(mac.notes.count == action.notes)
        #expect(server.unreadMarks.count == action.notes)
        await phone.sync()
        #expect(mac.device.placement(of: Self.room) == action.placement)
        #expect(phone.model.stored.placement(of: Self.room) == action.placement)
    }

    /// A short sleep: the sync does not stop, and the first answer after the
    /// wake is the one of a request from before the sleep. It does not have
    /// the change of the phone. The next answer does.
    @Test(arguments: [PhoneAction.snoozeLonger, nil])
    func anAnswerFromBeforeTheSleepDoesNotCount(action: PhoneAction?) async {
        let mac = await macBeforeDue()
        if let action {
            await act(action, on: InboxFakeDevice(.iphone, server))
        }
        let wake = due.addingTimeInterval(60)
        await mac.wake(at: wake)
        await mac.answer(requestedAt: due.addingTimeInterval(-10), isOld: true)
        #expect(mac.notes.isEmpty)
        await mac.answer(requestedAt: wake)
        #expect(mac.notes.count == (action == nil ? 1 : 0))
        await mac.answer(requestedAt: wake.addingTimeInterval(30))
        #expect(mac.notes.count == (action == nil ? 1 : 0))
    }

    /// No network after the wake, and a write that fails: the due time stays
    /// until an answer comes and the write lands. Then there is one note.
    @Test
    func aWakeWithNoNetworkKeepsTheDueTime() async {
        let mac = await macBeforeDue()
        mac.device.client.isOffline = true
        for minutes in [10.0, 20, 30] {
            await mac.wake(at: due.addingTimeInterval(minutes * 60))
        }
        #expect(mac.notes.isEmpty)
        #expect(mac.device.placement(of: Self.room) == .snoozed)

        await mac.answer(requestedAt: mac.time)
        #expect(mac.notes.isEmpty)
        #expect(mac.device.placement(of: Self.room) == .snoozed)

        mac.device.client.isOffline = false
        for _ in 0 ..< 3 {
            await mac.answer(requestedAt: mac.time)
        }
        #expect(mac.notes == [Self.room])
        #expect(mac.device.placement(of: Self.room) == .inbox)
    }

    /// An awake Mac keeps the exact time, with no answer. One that is busy
    /// for more than 5 seconds waits for the next answer.
    @Test(arguments: [(0.0, true), (4, true), (6, false)])
    func aBusyMacNotifiesAfterTheNextAnswer(secondsLate: Double, isAtOnce: Bool) async {
        let mac = await macBeforeDue()
        mac.time = due.addingTimeInterval(secondsLate)
        await mac.runsEnd()
        #expect(mac.notes.count == (isAtOnce ? 1 : 0))
        mac.time = due.addingTimeInterval(30)
        await mac.answer(requestedAt: due.addingTimeInterval(7))
        #expect(mac.notes == [Self.room])
    }

    /// The due time passed while the app was closed: the first answer of the
    /// launch is sufficient.
    @Test
    func aLaunchNotifiesAfterItsFirstAnswer() async {
        _ = await macBeforeDue()
        let launch = due.addingTimeInterval(7200)
        let mac = InboxFakeMac(server, time: launch.addingTimeInterval(2))
        await mac.answer(requestedAt: launch)
        #expect(mac.notes == [Self.room])
    }

    /// Two due times in one sleep, and an answer from between them: it is new
    /// enough for the first one only.
    @Test
    func eachDueTimeWaitsForItsOwnAnswer() async {
        let mac = await macBeforeDue()
        #expect(await mac.device.model.snooze(roomIds: [Self.other], until: due.addingTimeInterval(600)).value)
        await mac.wake(at: due.addingTimeInterval(1200))
        await mac.answer(requestedAt: due.addingTimeInterval(300))
        #expect(mac.notes == [Self.room])
        await mac.answer(requestedAt: mac.time)
        #expect(mac.notes == [Self.room, Self.other])
    }

    /// The clock was one day ahead during two answers and went back. The time
    /// of these answers does not count, with or without an answer after it.
    @Test(arguments: [true, false])
    func aClockThatWasAheadDoesNotMakeOldDataNew(answersAfterIt: Bool) async {
        let mac = InboxFakeMac(server, time: due.addingTimeInterval(86400))
        await mac.answer(requestedAt: mac.time.addingTimeInterval(-30))
        await mac.answer(requestedAt: mac.time)

        mac.time = due.addingTimeInterval(-1)
        let model = mac.device.model
        #expect(await model.snooze(roomIds: [Self.room], until: due).value)
        #expect(await model.snooze(roomIds: [Self.other], until: due.addingTimeInterval(36000)).value)
        if answersAfterIt {
            await mac.receive(requestedAt: due.addingTimeInterval(-30))
        } else {
            model.armDueTimer()
        }
        await mac.timerWaits()

        await mac.wake(at: due.addingTimeInterval(60))
        #expect(mac.notes.isEmpty)
        #expect(mac.device.placement(of: Self.room) == .snoozed)
        await mac.answer(requestedAt: mac.time)
        #expect(mac.notes == [Self.room])
        #expect(mac.device.placement(of: Self.other) == .snoozed)
    }

    /// The read after a new answer fails, so the states are still the old
    /// ones. The due time waits for the next answer with a good read.
    @Test
    func anAnswerWithAFailedReadDoesNotCount() async {
        let mac = await macBeforeDue()
        await mac.wake(at: due.addingTimeInterval(1800))
        mac.device.client.isStoreBroken = true
        await mac.device.model.refresh(requestedAt: mac.time)
        mac.device.client.isStoreBroken = false
        mac.device.model.armDueTimer()
        await mac.runsEnd()
        #expect(mac.notes.isEmpty)
        #expect(mac.device.placement(of: Self.room) == .snoozed)

        await mac.answer(requestedAt: mac.time)
        #expect(mac.notes == [Self.room])
    }

    /// The server is slow to take the write, and a second answer comes before
    /// the write ends. Two runs then handle one due time: one note.
    @Test
    func twoAnswersDuringOneWriteGiveOneNote() async {
        let mac = await macBeforeDue()
        await mac.wake(at: due.addingTimeInterval(1800))
        server.writes = []
        let (silence, end) = AsyncStream<Void>.makeStream()
        mac.device.client.silence = silence
        for _ in 0 ..< 2 {
            await mac.receive(requestedAt: mac.time)
            // The run goes on until it waits for the write.
            for _ in 0 ..< 50 { await Task.yield() }
        }
        #expect(server.writes.isEmpty)
        mac.device.client.silence = nil
        end.finish()
        await mac.runsEnd()
        #expect(mac.notes == [Self.room])
        #expect(server.unreadMarks == [Self.room])
        #expect(server.writes.count == 1)
    }

    /// Another timer cancels the run while the server is slow to answer the
    /// unread mark. The states have no due time now, so no later run gives the
    /// note: the canceled one does.
    @Test
    func aCanceledRunStillGivesItsNote() async {
        let mac = await macBeforeDue()
        await mac.wake(at: due.addingTimeInterval(1800))
        let (silence, end) = AsyncStream<Void>.makeStream()
        mac.device.client.markSilence = silence
        await mac.receive(requestedAt: mac.time)
        let run = mac.device.model.dueTimer
        await waitUntil { !server.unreadMarks.isEmpty }
        mac.device.model.armDueTimer()
        #expect(run?.isCancelled == true)
        #expect(mac.device.model.document.nextDueDate == nil)
        #expect(mac.notes.isEmpty)
        end.finish()
        await mac.runsEnd()
        #expect(mac.notes == [Self.room])
    }

    /// The server takes the write, sync brings the change back, and then the
    /// write ends with a time-out. No later run sees the chat as due, so this
    /// one notifies. A second run that waits for its write does not.
    @Test(arguments: [true, false])
    func aWriteThatFailsAfterTheServerTookItGivesOneNote(reminder: Bool) async {
        let mac = await macBeforeDue(reminder: reminder)
        await mac.wake(at: due.addingTimeInterval(1800))
        server.writes = []
        let (silence, end) = AsyncStream<Void>.makeStream()
        mac.device.client.silence = silence
        mac.device.client.losesAnswers = true
        for _ in 0 ..< 2 {
            await mac.receive(requestedAt: mac.time, isOld: true)
            for _ in 0 ..< 50 { await Task.yield() }
        }
        await waitUntil { !server.writes.isEmpty }
        #expect(server.writes.count == 1)
        await mac.receive(requestedAt: mac.time)
        #expect(mac.device.model.document.nextDueDate == nil)
        #expect(mac.notes.isEmpty)

        mac.device.client.silence = nil
        end.finish()
        await mac.runsEnd()
        mac.device.client.losesAnswers = false
        for _ in 0 ..< 3 { await mac.answer(requestedAt: mac.time) }
        #expect(mac.notes == [Self.room])
        #expect(server.unreadMarks == [Self.room])
    }

    /// The write fails and the server did not take it: the next answer
    /// handles the due time.
    @Test(arguments: [true, false])
    func aWriteThatTheServerDidNotTakeIsTriedAgain(reminder: Bool) async {
        let mac = await macBeforeDue(reminder: reminder)
        await mac.wake(at: due.addingTimeInterval(1800))
        mac.device.client.isOffline = true
        await mac.answer(requestedAt: mac.time)
        #expect(mac.notes.isEmpty)
        #expect(server.unreadMarks.isEmpty)
        mac.device.client.isOffline = false
        for _ in 0 ..< 3 { await mac.answer(requestedAt: mac.time) }
        #expect(mac.notes == [Self.room])
        #expect(server.unreadMarks == [Self.room])
    }
}
