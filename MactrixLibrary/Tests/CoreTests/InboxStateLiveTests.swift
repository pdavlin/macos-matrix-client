@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing

/// MATRIX-306: two signed-in clients on the dev account, one as the Mac and
/// one as the iPhone, with the real server, sync, and local store.
///
/// It runs only with `MATRIX_LIVE_TESTS=1`, because each run signs in two
/// times and the server limits the sign-ins. It needs `MATRIX_DEV_USER` and
/// `MATRIX_DEV_PASSWORD`. Never run it against the prod account (CLAUDE.md
/// hard rule 3). It puts the account data back and signs out.
@MainActor
struct InboxStateLiveTests {
    /// Not real rooms: the test changes no chat of the account.
    private static let rooms = ["!matrix-306-a:davlin.io", "!matrix-306-b:davlin.io"]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MATRIX_LIVE_TESTS"] == "1"), .timeLimit(.minutes(15)))
    func theMacAndThePhoneSeeTheChangesOfEachOther() async throws {
        let mac = try await LiveDevice(.mac)
        do {
            let phone = try await LiveDevice(.iphone)
            do {
                try await check(mac, phone)
            } catch {
                Issue.record(error)
            }
            await phone.end()
        } catch {
            Issue.record(error)
        }
        await mac.end()
    }

    private func check(_ mac: LiveDevice, _ phone: LiveDevice) async throws {
        let (first, second) = (Self.rooms[0], Self.rooms[1])
        try await mac.start()
        try await phone.start()

        // Phone then Mac, with both in sync. No read but the one that the
        // room list's `running` causes.
        #expect(await phone.model.archive(roomIds: [first]).value)
        #expect(await mac.shows { $0.placement(of: first) == .archived })
        #expect(await mac.model.unarchive(roomIds: [first]).value)
        #expect(await phone.shows { $0.placement(of: first) == .inbox })

        // At the same time, on two chats.
        async let onMac = mac.model.archive(roomIds: [first]).value
        async let onPhone = phone.model.snooze(roomIds: [second], until: .now.addingTimeInterval(3600)).value
        #expect(await onMac)
        #expect(await onPhone)
        for device in [mac, phone] {
            #expect(await device.shows { $0.placement(of: first) == .archived && $0.placement(of: second) == .snoozed })
        }

        // The phone has no sync while the Mac changes a chat. The first
        // write of the phone then waits for its sync.
        await phone.stop()
        #expect(await mac.model.unarchive(roomIds: [first]).value)
        try await phone.start()
        #expect(await phone.model.unsnooze(roomIds: [second]).value)
        for device in [mac, phone] {
            #expect(await device.shows { $0.placement(of: first) == .inbox && $0.placement(of: second) == .inbox })
        }
    }
}

@MainActor
private final class LiveDevice {
    private(set) var model: InboxStateModel
    private let client: Client
    private let device: DeviceKind
    private let folder = FileManager.default.temporaryDirectory.appending(path: "InboxStateLiveTests-\(UUID())")
    private var service: SyncService?
    private var stateHandle: TaskHandle?
    private var listener: Task<Void, Never>?
    private var hasRun = false
    private var original: String?
    private var hasOriginal = false

    init(_ device: DeviceKind) async throws {
        let environment = ProcessInfo.processInfo.environment
        let user = try #require(environment["MATRIX_DEV_USER"])
        let password = try #require(environment["MATRIX_DEV_PASSWORD"])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        client = try await MatrixClient.builder(for: .discovered(serverNameOrURL: "davlin.io"))
            .sqliteStore(config: SqliteStoreBuilder(dataPath: folder.path, cachePath: folder.path))
            .build()
        try await client.login(username: user, password: password, initialDeviceName: "matrix-306-\(device.rawValue)", deviceId: nil)
        self.device = device
        model = InboxStateModel(client: client, device: device) { MergedChatDocument() }
    }

    /// Starts sync with a new model, as a launch of the app does.
    func start() async throws {
        hasRun = false
        model = InboxStateModel(client: client, device: device, waitForFirstSync: { [weak self] in
            for _ in 0 ..< 100 where self?.hasRun == false {
                try? await Task.sleep(for: .milliseconds(100))
            }
            return self?.hasRun ?? false
        }, mergedChats: { MergedChatDocument() })
        let service = try await client.syncService().withOfflineMode().finish()
        let states = AsyncSDKListener<RoomListServiceState>()
        stateHandle = service.roomListService().state(listener: states)
        listener = states.deliver { [weak self] state in
            guard state == .running else { return }
            self?.hasRun = true
            await self?.model.refresh()
        }
        self.service = service
        await service.start()
        guard !hasOriginal else { return }
        while !hasRun {
            try await Task.sleep(for: .milliseconds(100))
        }
        original = try await client.accountData(eventType: InboxStateDocument.eventType(of: device))
        hasOriginal = true
    }

    func stop() async {
        await service?.stop()
        service = nil
        stateHandle?.cancel()
        listener?.cancel()
    }

    /// Waits at most 20 seconds for the states.
    func shows(_ condition: (InboxStateModel) -> Bool) async -> Bool {
        for _ in 0 ..< 200 {
            if condition(model) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// Puts the account data back, signs out, and removes the store.
    func end() async {
        do {
            if hasOriginal {
                let empty = try InboxStateDocument().jsonString()
                try await client.setAccountData(
                    eventType: InboxStateDocument.eventType(of: device),
                    content: original ?? empty
                )
            }
        } catch {
            Issue.record(error, "the account data of \(device.rawValue) is not restored")
        }
        await stop()
        do {
            try await client.logout()
        } catch {
            Issue.record(error, "\(device.rawValue) is not signed out")
        }
        try? FileManager.default.removeItem(at: folder)
    }
}
