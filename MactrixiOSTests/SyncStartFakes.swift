@testable import Core
import Foundation
import MatrixRustSDK

// The SDK fakes of `SyncStartTests` (MATRIX-304), also for
// `AppStateSignInRaceTests` (MATRIX-309). The SDK client is real, with a
// session that no server knows and an address where nothing answers.

@MainActor
extension HookedClient {
    /// A signed-in client with no store and no server. `waits` logs its SDK
    /// waits.
    static func makeClient(_ waits: WaitLog) async throws -> MatrixClient {
        // No store and no request (`MatrixClient.Homeserver`).
        let url = "http://127.0.0.1:1"
        let sdkClient = try await MatrixClient.builder(for: .known(url: url)).build()
        try await sdkClient.restoreSession(session: Session(
            accessToken: "token",
            refreshToken: nil,
            userId: "@dev:example.org",
            deviceId: "DEVICE",
            homeserverUrl: url,
            oauthData: nil,
            slidingSyncVersion: .native
        ))
        let hooked = HookedClient(unsafeFromHandle: sdkClient.uniffiCloneHandle())
        hooked.waits = waits
        let client = await MatrixClient(storeID: "SyncStartTests-\(UUID())", storePassphrase: "", client: hooked)
        // Not the keychain of the test host.
        client.removeSavedSession = {}
        client.keychainGate.use(UserSessionStore(save: { _ in }, load: { nil }))
        return client
    }
}

/// The waits of the SDK calls, in order. It runs one action inside one wait.
@MainActor
final class WaitLog {
    private(set) var names: [String] = []
    nonisolated(unsafe) var roomListLimit: UInt32?
    private var endIndex: Int?
    private var end: () async -> Void = {}

    func end(at index: Int, with action: @escaping () async -> Void) {
        endIndex = index
        end = action
    }

    func wait(_ name: String) async {
        names.append(name)
        if names.count - 1 == endIndex {
            await end()
        }
    }

    func description(_ index: Int) -> String {
        "ended at wait \(index) of \(names)"
    }
}

final class HookedClient: Client, @unchecked Sendable {
    /// "Failed retrieving user identity".
    private struct NoIdentity: Error {}

    nonisolated(unsafe) var waits: WaitLog!
    /// The account data by event type.
    nonisolated(unsafe) var accountData: [String: String] = [:]
    /// The room of every room ID.
    nonisolated(unsafe) var room: HookedRoom?
    /// A write ends when this stream ends.
    nonisolated(unsafe) var silence: AsyncStream<Void>?

    /// MATRIX-309: runs in `logout()`, where the SDK can save or load the
    /// session through the session delegate.
    nonisolated(unsafe) var duringLogout: (@MainActor @Sendable () async -> Void)?

    override func syncService() -> SyncServiceBuilder {
        let builder = HookedSyncServiceBuilder(unsafeFromHandle: super.syncService().uniffiCloneHandle())
        builder.waits = waits
        return builder
    }

    override func notificationClient(processSetup: NotificationProcessSetup) async throws -> NotificationClient {
        await waits.wait("notificationClient")
        return try await super.notificationClient(processSetup: processSetup)
    }

    /// MATRIX-309: the SDK's encryption setup ends when this stream ends.
    /// The verification controller loads after it, not in the start.
    let encryptionSetup = AsyncStream<Void>.makeStream()
    /// MATRIX-309: the loads of the verification controller that fail as
    /// the SDK's does before it has the own identity.
    nonisolated(unsafe) var controllerFailures = 0
    nonisolated(unsafe) var controllerLoads = 0
    let controller = FakeVerificationController(noHandle: .init())

    override func encryption() -> Encryption {
        let encryption = HookedEncryption(unsafeFromHandle: super.encryption().uniffiCloneHandle())
        encryption.setup = encryptionSetup.stream
        return encryption
    }

    /// The real one needs the identity that a first sync brings.
    @MainActor
    override func getSessionVerificationController() async throws -> SessionVerificationController {
        await waits.wait("verificationController")
        controllerLoads += 1
        if controllerLoads <= controllerFailures { throw NoIdentity() }
        return controller
    }

    override func accountData(eventType: String) async throws -> String? {
        await waits.wait("accountData")
        return accountData[eventType]
    }

    override func setAccountData(eventType _: String, content _: String) async throws {
        await waits.wait("setAccountData")
        guard let silence else { return }
        for await _ in silence {}
    }

    override func getRoom(roomId _: String) throws -> MatrixRustSDK.Room? {
        room
    }

    override func ignoredUsers() async throws -> [String] {
        []
    }

    override func logout() async throws {
        await waits.wait("logout")
        await duringLogout?()
    }
}

final class HookedRoom: MatrixRustSDK.Room, @unchecked Sendable {
    private struct NoInfo: Error {}

    nonisolated(unsafe) var infoReads = 0

    override func displayName() -> String? {
        "Room name"
    }

    override func avatarUrl() -> String? {
        nil
    }

    @MainActor
    override func roomInfo() async throws -> MatrixRustSDK.RoomInfo {
        infoReads += 1
        throw NoInfo()
    }
}

final class FakeVerificationController: SessionVerificationController, @unchecked Sendable {
    nonisolated(unsafe) var delegates = 0

    override func setDelegate(delegate _: SessionVerificationControllerDelegate?) {
        delegates += 1
    }
}

/// MATRIX-309: the SDK's encryption setup ends when `setup` ends.
final class HookedEncryption: Encryption, @unchecked Sendable {
    nonisolated(unsafe) var setup: AsyncStream<Void>!

    override func waitForE2eeInitializationTasks() async {
        for await _ in setup {}
    }
}

final class HookedSyncServiceBuilder: SyncServiceBuilder, @unchecked Sendable {
    nonisolated(unsafe) var waits: WaitLog!

    override func withOfflineMode() -> SyncServiceBuilder {
        let builder = HookedSyncServiceBuilder(unsafeFromHandle: super.withOfflineMode().uniffiCloneHandle())
        builder.waits = waits
        return builder
    }

    override func withRoomListTimelineLimit(limit: UInt32) -> SyncServiceBuilder {
        waits.roomListLimit = limit
        let builder = HookedSyncServiceBuilder(unsafeFromHandle: super.withRoomListTimelineLimit(limit: limit).uniffiCloneHandle())
        builder.waits = waits
        return builder
    }

    override func finish() async throws -> SyncService {
        await waits.wait("finish")
        let service = try await HookedSyncService(unsafeFromHandle: super.finish().uniffiCloneHandle())
        service.waits = waits
        return service
    }
}

final class HookedSyncService: SyncService, @unchecked Sendable {
    nonisolated(unsafe) var waits: WaitLog!

    override func roomListService() -> RoomListService {
        let service = HookedRoomListService(unsafeFromHandle: super.roomListService().uniffiCloneHandle())
        service.waits = waits
        return service
    }

    /// No request: the log is the result.
    override func start() async {
        await waits.wait("start")
    }

    override func stop() async {
        await waits.wait("stop")
    }
}

final class HookedRoomListService: RoomListService, @unchecked Sendable {
    nonisolated(unsafe) var waits: WaitLog!

    override func allRooms() async throws -> RoomList {
        await waits.wait("allRooms")
        return try await super.allRooms()
    }
}
