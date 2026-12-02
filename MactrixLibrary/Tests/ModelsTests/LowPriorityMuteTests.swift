import Foundation
@testable import Models
import Testing

/// MATRIX-273: a Low Priority room also gets the server mute, and gets its
/// earlier mode back when it leaves Low Priority.
struct LowPriorityMuteTests {
    private typealias Entry = LowPriorityMuteRecord.Entry

    // MARK: Record

    @Test
    func aMissingOrUnreadableRecordIsEmpty() {
        #expect(LowPriorityMuteRecord.read(nil) == LowPriorityMuteRecord())
        #expect(LowPriorityMuteRecord.read("not json") == LowPriorityMuteRecord())
        #expect(LowPriorityMuteRecord.read("{\"rooms\":{\"!a\":{\"previous_mode\":\"loud\"}}}") == LowPriorityMuteRecord())
    }

    @Test
    func theRecordReadsTheStoredShape() {
        let json = """
        {"rooms":{"!a:davlin.io":{"previous_mode":"all"},
        "!b:davlin.io":{"previous_mode":"mentions"},"!c:davlin.io":{"previous_mode":"default"}}}
        """
        let record = LowPriorityMuteRecord.read(json)
        #expect(record.rooms == [
            "!a:davlin.io": Entry(previousMode: .all),
            "!b:davlin.io": Entry(previousMode: .mentions),
            "!c:davlin.io": Entry(previousMode: .default),
        ])
    }

    @Test
    func theRecordWritesSortedKeysAndReadsBack() throws {
        let record = LowPriorityMuteRecord(rooms: [
            "!b:davlin.io": Entry(previousMode: .default),
            "!a:davlin.io": Entry(previousMode: .mentions),
        ])
        let json = try record.jsonString()
        #expect(json == "{\"rooms\":{\"!a:davlin.io\":{\"previous_mode\":\"mentions\"},\"!b:davlin.io\":{\"previous_mode\":\"default\"}}}")
        #expect(LowPriorityMuteRecord.read(json) == record)
        #expect(LowPriorityMuteRecord.eventType == "io.davlin.round.low_priority_mute")
    }

    // MARK: Rule: into Low Priority

    @Test
    func aLowPriorityRoomStoresItsModeThenMutes() {
        #expect(LowPriorityMuteRule.action(isLowPriority: true, userDefinedMode: .allMessages, entry: nil) == .mute(previous: .all))
        #expect(
            LowPriorityMuteRule.action(isLowPriority: true, userDefinedMode: .mentionsAndKeywordsOnly, entry: nil)
                == .mute(previous: .mentions)
        )
        #expect(LowPriorityMuteRule.action(isLowPriority: true, userDefinedMode: nil, entry: nil) == .mute(previous: .default))
    }

    /// The user muted it by hand: no record, so it stays muted on exit.
    @Test
    func aLowPriorityRoomThatIsMutedChangesNothing() {
        #expect(LowPriorityMuteRule.action(isLowPriority: true, userDefinedMode: .mute, entry: nil) == LowPriorityMuteRule.Action.none)
        #expect(
            LowPriorityMuteRule.action(isLowPriority: true, userDefinedMode: .mute, entry: Entry(previousMode: .all))
                == LowPriorityMuteRule.Action.none
        )
    }

    /// Another client unmuted a Low Priority room: it is muted again, and
    /// its entry keeps the mode from before Low Priority.
    @Test
    func anUnmutedLowPriorityRoomWithAnEntryKeepsTheEarlierMode() {
        #expect(
            LowPriorityMuteRule.action(isLowPriority: true, userDefinedMode: .allMessages, entry: Entry(previousMode: .mentions))
                == .mute(previous: .mentions)
        )
    }

    // MARK: Rule: out of Low Priority

    @Test
    func aRoomOutOfLowPriorityGetsItsEarlierModeBack() {
        for previous in [LowPriorityMuteRecord.PreviousMode.all, .mentions, .default] {
            #expect(
                LowPriorityMuteRule.action(isLowPriority: false, userDefinedMode: .mute, entry: Entry(previousMode: previous))
                    == .restore(previous)
            )
        }
    }

    /// Something else already changed the mode: only the entry goes.
    @Test
    func aRoomOutOfLowPriorityThatIsNotMutedForgetsItsEntry() {
        #expect(
            LowPriorityMuteRule.action(isLowPriority: false, userDefinedMode: .allMessages, entry: Entry(previousMode: .default))
                == .forget
        )
        #expect(LowPriorityMuteRule.action(isLowPriority: false, userDefinedMode: nil, entry: Entry(previousMode: .all)) == .forget)
    }

    /// A muted room with no record was muted by the user: never changed.
    @Test
    func aRoomWithNoEntryOutOfLowPriorityChangesNothing() {
        for mode in [LowPriorityMuteRule.Mode.allMessages, .mentionsAndKeywordsOnly, .mute] {
            #expect(LowPriorityMuteRule.action(isLowPriority: false, userDefinedMode: mode, entry: nil) == LowPriorityMuteRule.Action.none)
        }
        #expect(LowPriorityMuteRule.action(isLowPriority: false, userDefinedMode: nil, entry: nil) == LowPriorityMuteRule.Action.none)
    }

    /// The rule's own writes come back as room changes: after each write it
    /// asks for nothing more, so the reconcile does not loop.
    @Test
    func theRuleIsAFixedPointAfterItsOwnWrites() {
        // Into Low Priority: after the mute and the entry.
        #expect(
            LowPriorityMuteRule.action(isLowPriority: true, userDefinedMode: .mute, entry: Entry(previousMode: .all))
                == LowPriorityMuteRule.Action.none
        )
        // Out of Low Priority: after the restore and the entry removal.
        #expect(
            LowPriorityMuteRule.action(isLowPriority: false, userDefinedMode: .allMessages, entry: nil)
                == LowPriorityMuteRule.Action.none
        )
    }

    // MARK: Prefilter

    @Test
    func onlyRoomsThatCanNeedAChangeAreChecked() {
        #expect(LowPriorityMuteRule.needsCheck(isLowPriority: true, isMuted: false, hasEntry: false))
        #expect(!LowPriorityMuteRule.needsCheck(isLowPriority: true, isMuted: true, hasEntry: false))
        #expect(!LowPriorityMuteRule.needsCheck(isLowPriority: true, isMuted: true, hasEntry: true))
        #expect(LowPriorityMuteRule.needsCheck(isLowPriority: false, isMuted: true, hasEntry: true))
        #expect(LowPriorityMuteRule.needsCheck(isLowPriority: false, isMuted: false, hasEntry: true))
        #expect(!LowPriorityMuteRule.needsCheck(isLowPriority: false, isMuted: true, hasEntry: false))
    }
}
