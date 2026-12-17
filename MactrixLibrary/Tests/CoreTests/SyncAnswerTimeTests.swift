@testable import Core
import Foundation
import Testing

/// MATRIX-313: how new the data of a sync answer is.
struct SyncAnswerTimeTests {
    private func time(_ seconds: Double) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    /// The first answer after a sleep from 40 to 4000 has the time of the
    /// state before the sleep, and not the time when it came.
    @Test func aRequestStartsAtTheStateBeforeItsAnswer() {
        var requests = SyncRequestTime()
        #expect(requests.request(ofStateAt: time(10)) == nil)
        #expect(requests.request(ofStateAt: time(40)) == time(10))
        #expect(requests.request(ofStateAt: time(4000)) == time(40))
        #expect(requests.request(ofStateAt: time(4030)) == time(4000))
    }

    /// The reads of two answers can end in the wrong order.
    @Test func anOlderAnswerDoesNotMakeTheDataOlder() {
        var synced = SyncedThrough()
        #expect(synced.date(at: time(100)) == nil)
        synced.note(requestedAt: time(60), now: time(100))
        synced.note(requestedAt: time(30), now: time(100))
        synced.note(requestedAt: nil, now: time(100))
        #expect(synced.date(at: time(100)) == time(60))
    }

    /// The clock was ahead. A time from then does not count, also after the
    /// clock comes to that time again.
    @Test func aTimeLaterThanNowDoesNotCount() {
        var synced = SyncedThrough()
        synced.note(requestedAt: time(9000), now: time(9030))
        #expect(synced.date(at: time(100)) == nil)
        #expect(synced.date(at: time(9100)) == nil)

        synced.note(requestedAt: time(9000), now: time(130))
        #expect(synced.date(at: time(9100)) == nil)

        synced.note(requestedAt: time(9000), now: time(9030))
        synced.note(requestedAt: time(130), now: time(160))
        #expect(synced.date(at: time(160)) == time(130))
    }
}
