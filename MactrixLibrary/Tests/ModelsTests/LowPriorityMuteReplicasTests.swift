import Foundation
@testable import Models
import Testing

/// MATRIX-306: the Low Priority mute records of the Mac, the iPhone, and the
/// iPad, with the old event that only older builds write.
struct LowPriorityMuteReplicasTests {
    private static let old = #"{"rooms":{"!a":{"previous_mode":"mentions"},"!b":{"previous_mode":"default"}}}"#

    private func replicas(
        _ device: DeviceKind,
        _ events: [DeviceKind: String] = [:],
        old: String? = nil
    ) throws -> LowPriorityMuteReplicas {
        var replicas = LowPriorityMuteReplicas(device: device)
        try replicas.read(events, old: old)
        return replicas
    }

    private func date(_ milliseconds: Int64) -> Date {
        InboxRoomState.date(milliseconds: milliseconds)
    }

    /// Permanent: the server cannot delete account data.
    @Test
    func theEventTypes() {
        #expect(LowPriorityMuteRecord.eventType == "io.davlin.round.low_priority_mute")
        #expect(DeviceKind.allCases.map(LowPriorityMuteEvent.eventType(of:)) == [
            "io.davlin.round.low_priority_mute.mac",
            "io.davlin.round.low_priority_mute.iphone",
            "io.davlin.round.low_priority_mute.ipad",
        ])
    }

    @Test
    func theEventWritesSortedKeysAndReadsBack() throws {
        var mac = try replicas(.mac, old: Self.old)
        let first = try #require(mac.event(settingPreviousMode: .all, of: "!c", now: date(5000)))
        mac.didWrite(first)
        let second = try #require(mac.event(settingPreviousMode: nil, of: "!a", now: date(6000)))
        let json = try second.jsonString()
        #expect(json == #"{"rooms":{"!a":{"changed_at":6000},"!c":{"changed_at":5000,"previous_mode":"all"}},"version":1}"#)
        #expect(try LowPriorityMuteEvent.read(json) == second)
    }

    /// The first launch: no new event, and the old one has entries.
    @Test(arguments: DeviceKind.allCases)
    func theOldEventAloneIsTheRecord(device: DeviceKind) throws {
        let replicas = try replicas(device, old: Self.old)
        #expect(try replicas.record == LowPriorityMuteRecord.read(Self.old))
        #expect(replicas.event(settingPreviousMode: .mentions, of: "!a", now: date(5000)) == nil)
        #expect(replicas.event(settingPreviousMode: nil, of: "!not", now: date(5000)) == nil)
    }

    /// An older build on the phone writes the old event from an old copy, and
    /// brings "!a" back. The removal wins, so the room has no entry, and a
    /// mute that the user sets on it stays. The removal is never cleaned up
    /// while the old event has the room.
    @Test
    func anEntryThatAnOlderBuildBringsBackDoesNotCount() throws {
        var mac = try replicas(.mac, old: Self.old)
        let removed = try #require(mac.event(settingPreviousMode: nil, of: "!a", now: date(5000)))
        mac.didWrite(removed)
        try mac.read([.mac: removed.jsonString()], old: #"{"rooms":{"!b":{"previous_mode":"default"}}}"#)
        #expect(mac.record.rooms.keys.sorted() == ["!b"])

        try mac.read([.mac: removed.jsonString()], old: Self.old)
        #expect(mac.record.rooms.keys.sorted() == ["!b"])
        let later = try #require(mac.event(settingPreviousMode: .all, of: "!c", now: date(5000 + 90 * 24 * 60 * 60 * 1000)))
        #expect(later.rooms.entries[LowPriorityMuteKey("!a")]?.value == nil)
        #expect(later.rooms.entries.count == 2)
    }

    /// An older build removes an entry there: with no new event for the room
    /// the entry is gone, and an entry of a new build stays.
    @Test
    func aRemovalOfAnOlderBuildCountsOnlyForTheOldEntry() throws {
        let mac = #"{"rooms":{"!a":{"changed_at":5000,"previous_mode":"all"}},"version":1}"#
        let record = try replicas(.mac, [.mac: mac], old: #"{"rooms":{}}"#).record
        #expect(record.rooms == ["!a": .init(previousMode: .all)])
    }

    /// With the same stamp the removal wins: an entry could end a mute that
    /// the user set.
    @Test
    func withTheSameStampTheRemovalWins() throws {
        let live = #"{"rooms":{"!a":{"changed_at":5000,"previous_mode":"all"}},"version":1}"#
        let removal = #"{"rooms":{"!a":{"changed_at":5000}},"version":1}"#
        #expect(try replicas(.mac, [.mac: live, .iphone: removal]).record.rooms.isEmpty)
        #expect(try replicas(.mac, [.mac: removal, .iphone: live]).record.rooms.isEmpty)
    }

    /// A chat goes to Low Priority and back before sync returns a write. Then
    /// the first write comes back: the entry stays removed.
    @Test
    func anEchoOfAnEarlierWriteBringsNoEntryBack() throws {
        var mac = try replicas(.mac)
        let entered = try #require(mac.event(settingPreviousMode: .all, of: "!a", now: date(5000)))
        mac.didWrite(entered)
        let left = try #require(mac.event(settingPreviousMode: nil, of: "!a", now: date(5001)))
        mac.didWrite(left)
        for echo in [nil, entered, nil] {
            try mac.read(echo.map { try [.mac: $0.jsonString()] } ?? [:], old: nil)
            #expect(mac.record.rooms.isEmpty)
        }
    }

    @Test(arguments: ["not json", #"{"rooms":{},"version":2}"#, #"{"rooms":{"!a":{"changed_at":1,"previous_mode":"loud"}},"version":1}"#])
    func anUnreadableOrNewerEventThrows(event: String) {
        #expect(throws: (any Error).self) { try replicas(.mac, [.iphone: event]) }
        #expect(throws: (any Error).self) { try replicas(.mac, [.mac: event]) }
    }
}
