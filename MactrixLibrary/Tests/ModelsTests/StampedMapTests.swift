import Foundation
@testable import Models
import Testing

/// MATRIX-306: the merge of the values that more than one device writes.
struct StampedMapTests {
    private typealias Map = StampedMap<InboxRegisterKey>
    private typealias Value = InboxRegisterKey.Value

    private static let placement = InboxRegisterKey(roomId: "!a", register: .placement)
    private static let reminder = InboxRegisterKey(roomId: "!a", register: .reminder)
    private static let month: Int64 = 30 * 24 * 60 * 60 * 1000

    private func map(_ value: Value?, _ stamp: Int64) -> Map {
        map(Self.placement, value, stamp)
    }

    private func map(_ key: InboxRegisterKey, _ value: Value?, _ stamp: Int64) -> Map {
        Map([key: .init(value: value, stamp: stamp)])
    }

    /// Every pair and triple of these gives one result in any order, and a
    /// second merge changes nothing.
    @Test
    func theOrderOfTheMergeDoesNotMatter() {
        let values: [Value?] = [
            nil, .archived(at: 1), .archived(at: 2), .snoozed(until: 5, at: 1), .snoozed(until: 5, at: nil), .snoozed(until: 6, at: 1),
        ]
        let maps = values.flatMap { value in [2, 3].map { map(value, $0) } }
            + [map(Self.reminder, nil, 2), map(Self.reminder, .reminder(at: 9, setAt: 1), 2), Map()]
        for first in maps {
            #expect(first.merging(first) == first)
            for second in maps {
                let both = first.merging(second)
                #expect(both == second.merging(first))
                #expect(both.merging(first) == both)
                for third in maps {
                    #expect(both.merging(third) == first.merging(second.merging(third)))
                }
            }
        }
    }

    @Test
    func theNewerStampWinsForAStateAndForARemoval() {
        let archived = Value.archived(at: 1)
        #expect(map(archived, 5).merging(map(nil, 6)) == map(nil, 6))
        #expect(map(archived, 6).merging(map(nil, 5)) == map(archived, 6))
    }

    /// The state that shows the chat, and the reminder that still fires.
    @Test
    func withTheSameStampNoChatIsHiddenAndNoReminderIsLost() {
        #expect(map(.archived(at: 1), 5).merging(map(nil, 5)) == map(nil, 5))
        #expect(map(.archived(at: 1), 5).merging(map(.snoozed(until: 9, at: 1), 5)) == map(.snoozed(until: 9, at: 1), 5))
        let live = map(Self.reminder, .reminder(at: 9, setAt: 1), 5)
        #expect(live.merging(map(Self.reminder, nil, 5)) == live)
    }

    @Test
    func anEntryIsNeverOlderThanItsOwnTime() {
        #expect(Map.Entry(value: .archived(at: 7), stamp: 3).stamp == 7)
        #expect(Map.Entry(value: .snoozed(until: 99, at: 7), stamp: 0).stamp == 7)
        #expect(Map.Entry(value: .reminder(at: 99, setAt: nil), stamp: 0).stamp == 0)
    }

    // MARK: Cleanup

    @Test
    func theCleanupDropsOnlyWhatANewerEntryReplaces() {
        var own = map(.archived(at: 1), 5)
        own.cleanUp(stored: own, others: own, earlier: own, now: 10)
        #expect(own == map(.archived(at: 1), 5))
        own.cleanUp(stored: own, others: map(nil, 6), earlier: Map(), now: 10)
        #expect(own == Map())
    }

    /// A removal must outlive each older entry of another device.
    @Test
    func aRemovalStaysWhileAnotherEventHasTheRoom() {
        var own = map(nil, 5)
        own.cleanUp(stored: own, others: map(.archived(at: 1), 4), earlier: Map(), now: 5 + 10 * Self.month)
        #expect(own == map(nil, 5))
        own.cleanUp(stored: own, others: Map(), earlier: Map(), now: 4 + Self.month)
        #expect(own == map(nil, 5))
        own.cleanUp(stored: own, others: Map(), earlier: Map(), now: 5 + Self.month)
        #expect(own == Map())
    }

    /// The end of an old archive is old from the start. The store has the
    /// archive, or nothing yet, until sync brings the removal.
    @Test
    func anOldRemovalStaysUntilTheStoreHasIt() {
        var own = map(nil, 5)
        for stored in [map(.archived(at: 1), 4), Map()] {
            own.cleanUp(stored: stored, others: Map(), earlier: Map(), now: 5 + 10 * Self.month)
            #expect(own == map(nil, 5))
        }
    }

    /// Three devices ended one entry by a rule. The one of the first kind
    /// stays until it is the only one.
    @Test
    func ofEqualOldRemovalsOnlyOneStaysAndThenNone() {
        let removal = map(nil, 5)
        let now = 5 + Self.month
        var events = [removal, removal, removal]
        for expected in [[removal, Map(), Map()], [Map(), Map(), Map()]] {
            let before = events
            for index in events.indices {
                let earlier = before[..<index].reduce(Map()) { $0.merging($1) }
                let others = before[(index + 1)...].reduce(earlier) { $0.merging($1) }
                events[index].cleanUp(stored: before[index], others: others, earlier: earlier, now: now)
            }
            #expect(events == expected)
        }
    }

    /// A new removal, and one that the store does not have, both stay.
    @Test
    func anEqualRemovalGoesOnlyWhenItIsOldAndStored() {
        var own = map(nil, 5)
        own.cleanUp(stored: own, others: own, earlier: own, now: 4 + Self.month)
        #expect(own == map(nil, 5))
        own.cleanUp(stored: map(.archived(at: 1), 4), others: own, earlier: own, now: 5 + Self.month)
        #expect(own == map(nil, 5))
    }

    /// The winner of two entries with one stamp is fixed, so the other one
    /// can go.
    @Test
    func anEntryThatLosesWithTheSameStampGoes() {
        var archived = map(.archived(at: 1), 5), removal = map(nil, 5)
        removal.cleanUp(stored: removal, others: archived, earlier: archived, now: 10)
        #expect(removal == map(nil, 5))
        archived.cleanUp(stored: archived, others: removal, earlier: Map(), now: 10)
        #expect(archived == Map())
    }

    /// The store changed between the reads. The removal looks like the only
    /// entry, and the iPhone's event can still have the archive.
    @Test
    func aReadFromTwoTimesCleansNothingUp() throws {
        let other = InboxRegisterKey(roomId: "!b", register: .placement)
        let now = date(5 + Self.month)
        for isOneState in [true, false] {
            var replicas = StampedReplicas<InboxRegisterKey>()
            replicas.read([.mac: map(nil, 5)], device: .mac, isOneState: isOneState)
            let event = try #require(replicas.event(after: [(other, .archived(at: 1))], kind: .action, now: now))
            #expect(event.entries.keys.contains(Self.placement) == !isOneState)
        }
    }

    @Test
    func aStateNeverExpires() {
        var own = map(.archived(at: 1), 5)
        own.cleanUp(stored: own, others: Map(), earlier: Map(), now: 100 * Self.month)
        #expect(own == map(.archived(at: 1), 5))
    }

    // MARK: Stamps and the last write

    private func date(_ milliseconds: Int64) -> Date {
        InboxRoomState.date(milliseconds: milliseconds)
    }

    /// The clock of the other device is an hour ahead. The user's later
    /// change still wins.
    @Test
    func anActionAfterASeenChangeWinsWithAnyClock() throws {
        var replicas = StampedReplicas<InboxRegisterKey>()
        replicas.read([.iphone: map(.archived(at: 1), 3_600_000)], device: .mac)
        let event = try #require(replicas.event(after: [(Self.placement, nil)], kind: .action, now: date(1000)))
        #expect(event == map(nil, 3_600_001))
        replicas.didWrite(event)
        #expect(replicas.merged == event)
    }

    /// The other device changed the chat again before this device saw it.
    @Test
    func aRuleNeverEndsANewerChangeThatItDidNotSee() throws {
        var replicas = StampedReplicas<InboxRegisterKey>()
        replicas.read([.iphone: map(.snoozed(until: 50, at: 1), 10)], device: .mac)
        let event = try #require(replicas.event(after: [(Self.placement, nil)], kind: .automatic, now: date(1000)))
        #expect(event == map(nil, 11))
        let again = map(.snoozed(until: 900, at: 1), 49)
        #expect(event.merging(again) == again)
    }

    @Test
    func theLastWriteStaysUntilTheStoreHasIt() throws {
        var replicas = StampedReplicas<InboxRegisterKey>()
        let first = try #require(replicas.event(after: [(Self.placement, .archived(at: 1))], kind: .action, now: date(10)))
        replicas.didWrite(first)
        // The old event, also after a long time, and with a change of the
        // other device.
        let other = InboxRegisterKey(roomId: "!b", register: .placement)
        replicas.read([.iphone: map(other, .archived(at: 2), 2)], device: .mac)
        #expect(replicas.merged.entries.count == 2)
        // The next write starts from the first one.
        let second = try #require(replicas.event(after: [(Self.reminder, .reminder(at: 99, setAt: 1))], kind: .action, now: date(20)))
        #expect(second.entries.keys.contains(Self.placement))
        // The store has the event. Then a new event of the same kind of
        // device counts as it is.
        replicas.read([.mac: first], device: .mac)
        replicas.read([:], device: .mac)
        #expect(replicas.merged == Map())
    }

    @Test
    func aChangeToTheSameStateWritesNothing() {
        var replicas = StampedReplicas<InboxRegisterKey>()
        #expect(replicas.event(after: [(Self.placement, nil)], kind: .action, now: date(10)) == nil)
        replicas.read([.mac: map(.archived(at: 1), 1)], device: .mac)
        #expect(replicas.event(after: [(Self.placement, .archived(at: 1))], kind: .action, now: date(10)) == nil)
    }
}
