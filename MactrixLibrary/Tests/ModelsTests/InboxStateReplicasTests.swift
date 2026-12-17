import Foundation
@testable import Models
import Testing

/// MATRIX-306: the inbox states of the Mac, the iPhone, and the iPad.
struct InboxStateReplicasTests {
    /// The event as a Mac before MATRIX-306 writes it: no stamps.
    private static let today = #"{"rooms":{"!arch":{"archived_at":1000},"#
        + #""!both":{"archived_at":1000,"remind_at":9000,"remind_set_at":1500},"#
        + #""!rem":{"remind_at":9000,"remind_set_at":1500},"!snooze":{"snoozed_at":1200,"snoozed_until":8000}},"version":1}"#

    private func replicas(_ device: DeviceKind, _ events: [DeviceKind: String]) -> InboxStateReplicas {
        var replicas = InboxStateReplicas(device: device)
        replicas.read(events.mapValues { InboxStateDocument.read($0) })
        return replicas
    }

    private func date(_ milliseconds: Int64) -> Date {
        InboxRoomState.date(milliseconds: milliseconds)
    }

    // MARK: Names and shape

    /// Permanent: the server cannot delete account data.
    @Test
    func theEventTypes() {
        #expect(DeviceKind.allCases.map(InboxStateDocument.eventType(of:)) == [
            "io.davlin.matrixclient.inbox_state",
            "io.davlin.matrixclient.inbox_state.iphone",
            "io.davlin.matrixclient.inbox_state.ipad",
        ])
    }

    /// `rooms` has the shape that a build from before the stamps reads, and
    /// nothing else goes in it.
    @Test
    func theStampsAreNotInTheRooms() throws {
        let mac = replicas(.mac, [.mac: Self.today])
        let event = try #require(mac.event(kind: .action, now: date(5000)) { document in
            document.unarchive(["!arch"])
            document.archive(["!new"], at: date(4000))
        })
        let expected = #"{"rooms":{"!both":{"archived_at":1000,"remind_at":9000,"remind_set_at":1500},"!new":{"archived_at":4000},"#
            + #""!rem":{"remind_at":9000,"remind_set_at":1500},"!snooze":{"snoozed_at":1200,"snoozed_until":8000}},"#
            + #""stamps":{"!arch":{"placement":5000},"!new":{"placement":5000}},"version":1}"#
        #expect(try event.jsonString() == expected)
        #expect(InboxStateDocument.read(expected) == .parsed(event))
    }

    @Test
    func fieldsThatThisBuildDoesNotKnowStay() throws {
        let json = #"{"future":true,"rooms":{"!a":{"archived_at":1000,"pin":"x"}},"version":1}"#
        let event = try #require(replicas(.mac, [.mac: json]).event(kind: .action, now: date(5000)) { $0.archive(["!b"], at: date(1)) })
        let written = try event.jsonString()
        #expect(written.contains(#""future":true"#))
        #expect(written.contains(#""pin":"x""#))
    }

    /// A newer build has one more part, "pinned". Its stamp stays, and its
    /// state too, also when the parts that this build knows end: the stamp
    /// alone would be a removal.
    @Test
    func aPartThatThisBuildDoesNotKnowStays() throws {
        let json = #"{"rooms":{"!a":{"archived_at":1000,"pinned_at":7},"!b":{"pinned_at":8}},"#
            + #""stamps":{"!a":{"pinned":7,"placement":1000},"!b":{"pinned":8},"!c":{"pinned":9}},"version":1}"#
        let mac = replicas(.mac, [.mac: json])
        #expect(mac.document.rooms.count == 1)
        let event = try #require(mac.event(kind: .action, now: date(5000)) { $0.unarchive(["!a"]) })
        let expected = #"{"rooms":{"!a":{"pinned_at":7},"!b":{"pinned_at":8}},"#
            + #""stamps":{"!a":{"pinned":7,"placement":5000},"!b":{"pinned":8},"!c":{"pinned":9}},"version":1}"#
        #expect(try event.jsonString() == expected)
        #expect(InboxStateDocument.read(expected) == .parsed(event))
    }

    // MARK: First launch

    /// The same rooms as before, on each device.
    @Test(arguments: DeviceKind.allCases)
    func todaysEventShowsTheSameRooms(device: DeviceKind) {
        let document = replicas(device, [.mac: Self.today]).document
        #expect(document.rooms == InboxStateDocument.read(Self.today).document.rooms)
        #expect(document.rooms.count == 4)
        #expect(document.roomIds(in: .archived, merges: MergedChatDocument()) == ["!arch", "!both"])
        #expect(document.roomIds(in: .snoozed, merges: MergedChatDocument()) == ["!snooze"])
    }

    // MARK: Merge

    @Test
    func anArchiveOnThePhoneKeepsANewReminderOfTheMac() throws {
        let phone = replicas(.iphone, [:])
        let archived = try #require(phone.event(kind: .action, now: date(6000)) { $0.archive(["!a"], at: date(1)) })
        let mac = replicas(.mac, [:])
        let reminded = try #require(mac.event(kind: .action, now: date(5000)) { $0.remind(["!a"], at: date(9000), setAt: date(1)) })
        let state = try replicas(.mac, [.mac: reminded.jsonString(), .iphone: archived.jsonString()]).document.state(of: "!a")
        #expect(state.archivedAt != nil)
        #expect(state.remindAt != nil)
    }

    /// The Mac's event loses what the phone's newer entry replaces.
    @Test
    func theNextWriteDropsAReplacedEntry() throws {
        let phone = #"{"rooms":{},"stamps":{"!arch":{"placement":2000}},"version":1}"#
        let mac = replicas(.mac, [.mac: Self.today, .iphone: phone])
        #expect(mac.document.placement(of: "!arch") == .inbox)
        let event = try #require(mac.event(kind: .action, now: date(5000)) { $0.unsnooze(["!snooze"]) })
        #expect(event.state(of: "!arch").isEmpty)
        #expect(event.stamps == ["!snooze": [.placement: 5000]])
    }

    @Test(arguments: [
        (#"{"rooms":[1]}"#, DeviceEventProblem.unreadable(.ipad)),
        (#"{"rooms":{},"version":2}"#, .newerVersion(.ipad)),
        (#"{"rooms":{},"stamps":{"!a":{"placement":"x"}}}"#, .unreadable(.ipad)),
    ])
    func anUnreadableOrNewerEventStopsTheWrites(event: String, problem: DeviceEventProblem) {
        let mac = replicas(.mac, [.mac: Self.today, .ipad: event])
        #expect(mac.problem == problem)
        #expect(mac.document.placement(of: "!arch") == .archived)
        #expect(replicas(.mac, [.mac: Self.today]).problem == nil)
    }

    @Test
    func theReasonNamesTheDevice() {
        let reasons: [(DeviceEventProblem, String)] = [
            (.newerVersion(.mac), "Your Mac has a newer version of Round. Update Round on this iPhone."),
            (.newerVersion(.iphone), "A newer version of Round saved your chats. Update Round on this iPhone."),
            (.unreadable(.mac), "Round cannot read what your Mac saved."),
            (.unreadable(.iphone), "Round cannot read what this iPhone saved."),
        ]
        for (problem, reason) in reasons {
            #expect(problem.reason(on: .iphone) == reason)
        }
        #expect(InboxNotice.failed("archive Alice", because: reasons[2].1).message
            == "Could not archive Alice. Round cannot read what your Mac saved.")
        #expect(InboxNotice.failed("archive Alice").message == "Could not archive Alice")
    }

    // MARK: A Mac that goes back to a build from before the stamps

    /// The old build archived the chat again at 7000 and left the stamp of
    /// the first archive. The entry has the time of the archive.
    @Test
    func anEntryOfAnOldMacHasItsOwnTime() {
        let mac = #"{"rooms":{"!a":{"archived_at":7000}},"stamps":{"!a":{"placement":3000}},"version":1}"#
        func shown(phoneRemovalAt stamp: Int64) -> InboxPlacement {
            let phone = #"{"rooms":{},"stamps":{"!a":{"placement":\#(stamp)}},"version":1}"#
            return replicas(.mac, [.mac: mac, .iphone: phone]).document.placement(of: "!a")
        }
        #expect(shown(phoneRemovalAt: 6999) == .archived)
        #expect(shown(phoneRemovalAt: 7000) == .inbox)
        #expect(shown(phoneRemovalAt: 7001) == .inbox)
    }

    /// The old build removed the entry and left its stamp: a removal at the
    /// time of the stamp. It wins over an older entry of the phone and over
    /// one with the same stamp. A newer one wins over it.
    @Test
    func aRemovalOfAnOldMacHasTheStampThatIsLeft() {
        let mac = #"{"rooms":{},"stamps":{"!a":{"placement":3000}},"version":1}"#
        func shown(phoneArchiveAt stamp: Int64) -> InboxPlacement {
            let phone = #"{"rooms":{"!a":{"archived_at":100}},"stamps":{"!a":{"placement":\#(stamp)}},"version":1}"#
            return replicas(.mac, [.mac: mac, .iphone: phone]).document.placement(of: "!a")
        }
        #expect(shown(phoneArchiveAt: 2999) == .inbox)
        #expect(shown(phoneArchiveAt: 3000) == .inbox)
        #expect(shown(phoneArchiveAt: 3001) == .archived)
    }
}
