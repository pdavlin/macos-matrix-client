@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing

/// MATRIX-304: the sync start reads the inbox states, and the Mac's activity
/// rule can write them to the server. A server that does not answer must not
/// hold the read, and the writes stay in order.
@MainActor
struct InboxStateModelTests {
    private static let room = "!a:example.org"
    private static let archivedAt = Date(timeIntervalSince1970: 1_800_000_000)

    /// One archived room that got a newer message from another person, on a
    /// server that is silent until `silence` ends.
    private func makeClient(silence: AsyncStream<Void>) throws -> FakeClient {
        var archived = InboxStateDocument()
        archived.archive([Self.room], at: Self.archivedAt)
        let client = FakeClient(noHandle: .init())
        client.stored[InboxStateDocument.eventType] = try archived.jsonString()
        client.silence = silence
        return client
    }

    @Test func theReadWaitsForNoWrite() async throws {
        let (silence, endSilence) = AsyncStream<Void>.makeStream()
        let client = try makeClient(silence: silence)
        let model = InboxStateModel(client: client) { MergedChatDocument() }

        #expect(await model.read())

        #expect(model.hiddenRoomIds == [Self.room])
        #expect(client.writes.isEmpty)
        endSilence.finish()
    }

    @Test func theActivityRuleWritesBeforeALaterAction() async throws {
        let (silence, endSilence) = AsyncStream<Void>.makeStream()
        let client = try makeClient(silence: silence)
        let model = InboxStateModel(client: client) { MergedChatDocument() }
        await model.read()

        let rule = Task { await model.checkActivity() }
        while client.writes.isEmpty {
            await Task.yield()
        }
        // The rule's write waits for the server. The user snoozes the chat.
        let action = await model.snooze(roomIds: [Self.room], until: .distantFuture)
        #expect(client.writes.count == 1)
        endSilence.finish()
        await rule.value
        #expect(await action.value)

        #expect(client.writes.count == 2)
        let first = InboxStateDocument.read(client.writes.first).document
        #expect(first.state(of: Self.room).archivedAt == nil)
        #expect(first.state(of: Self.room).snoozedUntil == nil)
        #expect(model.snoozedUntil(of: Self.room) != nil)
    }
}

private final class FakeClient: Client, @unchecked Sendable {
    nonisolated(unsafe) var stored: [String: String] = [:]
    nonisolated(unsafe) var writes: [String] = []
    nonisolated(unsafe) var silence: AsyncStream<Void>!

    override func accountData(eventType: String) async throws -> String? {
        stored[eventType]
    }

    @MainActor
    override func setAccountData(eventType: String, content: String) async throws {
        writes.append(content)
        for await _ in silence {}
        stored[eventType] = content
    }

    override func getRoom(roomId _: String) throws -> MatrixRustSDK.Room? {
        FakeRoom(noHandle: .init())
    }
}

private final class FakeRoom: MatrixRustSDK.Room, @unchecked Sendable {
    override func latestEvent() async -> LatestEventValue {
        .remoteInvite(timestamp: 1_800_000_060_000, inviter: nil, inviterProfile: .unavailable)
    }
}
