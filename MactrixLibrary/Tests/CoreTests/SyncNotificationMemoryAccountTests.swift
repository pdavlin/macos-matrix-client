@testable import Core
import Foundation
import Models
import Testing

/// MATRIX-309: the Mac's notification memory (MATRIX-317) keeps its account.
@MainActor
struct SyncNotificationMemoryAccountTests {
    private static let start = Date(timeIntervalSince1970: 1000)

    /// MATRIX-309: the saved session was gone with no sign-out, and another
    /// account signs in. The memory of the first account is not used, so
    /// the unread chats of the new account give no notification.
    @Test
    func theMemoryOfAnotherAccountIsNotUsed() {
        var saved: SyncNotificationMemory?
        let memory = SyncNotificationMemory(start: Self.start, last: ["!a": "1"], userId: "@first:example.org")
        SyncNotificationQueue(memory: memory) { saved = $0 }.start(userId: "@second:example.org", at: Self.start + 10)
        #expect(saved == .init(start: Self.start + 10, userId: "@second:example.org"))

        // The same account keeps its memory.
        SyncNotificationQueue(memory: memory) { saved = $0 }.start(userId: "@first:example.org", at: Self.start + 10)
        #expect(saved == memory)

        // The SDK did not tell the account: the memory stays.
        SyncNotificationQueue(memory: memory) { saved = $0 }.start(userId: nil, at: Self.start + 10)
        #expect(saved == memory)
    }

    /// MATRIX-309: a memory from the build before has no account. Only the
    /// account of that time wrote it, so the next account takes it.
    @Test
    func aMemoryWithNoAccountIsTaken() throws {
        let old = try JSONDecoder().decode(
            SyncNotificationMemory.self,
            from: Data(#"{"start": 1000, "last": {"!a": "1"}}"#.utf8)
        )
        #expect(old == .init(start: Date(timeIntervalSinceReferenceDate: 1000), last: ["!a": "1"]))
        var saved: SyncNotificationMemory?
        SyncNotificationQueue(memory: old) { saved = $0 }.start(userId: "@first:example.org", at: .distantFuture)
        #expect(saved == .init(start: old.start, last: old.last, userId: "@first:example.org"))
    }
}
