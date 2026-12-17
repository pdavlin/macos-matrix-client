@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing
import Utils

/// A Synapse on this Mac, for tests that need a server but no account of a
/// person (MATRIX-312). `MATRIX_LOCAL_SERVER` has its address, for example
/// `http://127.0.0.1:18312`. The server needs open registration
/// (`enable_registration_without_verification`) and high rate limits.
enum LocalServer {
    static let url = accepted(ProcessInfo.processInfo.environment["MATRIX_LOCAL_SERVER"])

    /// The address with nothing but its port, or nil when its host is not
    /// 127.0.0.1.
    static func accepted(_ address: String?) -> String? {
        guard let url = address.flatMap(URL.init(string:)), url.scheme == "http", url.host() == "127.0.0.1", let port = url.port
        else { return nil }
        return "http://127.0.0.1:\(port)"
    }

    struct Failure: Error {
        let status: Int
        let answer: String
    }

    @discardableResult
    static func call(_ method: String, _ path: String, _ body: [String: Any]? = nil, token: String? = nil) async throws -> [String: Any] {
        let base = try #require(url)
        var request = try URLRequest(url: #require(URL(string: base + "/_matrix/client/v3/" + path)))
        request.httpMethod = method
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw Failure(status: status, answer: String(bytes: data, encoding: .utf8) ?? "")
        }
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

/// A throwaway user of the local server, without the SDK.
struct LocalUser {
    let name: String
    let id: String
    let token: String
    static let password = "local-test"

    static func register(_ name: String) async throws -> LocalUser {
        let name = "\(name)-\(UUID().uuidString.prefix(8).lowercased())"
        let answer = try await LocalServer.call(
            "POST", "register",
            ["username": name, "password": password, "auth": ["type": "m.login.dummy"]]
        )
        return try LocalUser(
            name: name,
            id: #require(answer["user_id"] as? String),
            token: #require(answer["access_token"] as? String)
        )
    }

    @discardableResult
    func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        try await LocalServer.call(method, path, body, token: token)
    }

    /// A room that `other` joined.
    func room(_ name: String, with other: LocalUser, encrypted: Bool = false) async throws -> String {
        var body: [String: Any] = ["name": name, "preset": "private_chat", "invite": [other.id]]
        if encrypted {
            body["initial_state"] = [["type": "m.room.encryption", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]]
        }
        let room = try #require(try await call("POST", "createRoom", body)["room_id"] as? String)
        try await other.call("POST", "join/\(room)", [:])
        return room
    }

    @discardableResult
    func send(_ type: String, _ content: [String: Any], in room: String) async throws -> String {
        let answer = try await call("PUT", "rooms/\(room)/send/\(type)/\(UUID().uuidString)", content)
        return try #require(answer["event_id"] as? String)
    }

    @discardableResult
    func text(_ body: String, in room: String) async throws -> String {
        try await send("m.room.message", ["msgtype": "m.text", "body": body], in: room)
    }

    /// The account read up to `event` on another device.
    func read(_ event: String, in room: String) async throws {
        try await call("POST", "rooms/\(room)/receipt/m.read/\(event)", [:])
    }

    @discardableResult
    func react(_ key: String, to event: String, in room: String) async throws -> String {
        try await send("m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": event, "key": key]], in: room)
    }

    func setTopic(_ topic: String, in room: String) async throws {
        try await call("PUT", "rooms/\(room)/state/m.room.topic", ["topic": topic])
    }

    func rename(to name: String, in room: String) async throws {
        let id = try #require(id.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        try await call("PUT", "rooms/\(room)/state/m.room.member/\(id)", ["membership": "join", "displayname": name])
    }
}

/// An SDK client of a local user with the options of the Mac app or the iOS
/// app, and its own store. It saves no session, so it does not touch the
/// keychain.
@MainActor
final class LocalDevice {
    let client: Client
    let folder: URL
    private(set) var model: InboxStateModel
    private(set) var tracker = UnreadChatsTracker()
    private(set) var hasRun = false
    let kind: DeviceKind
    private var service: SyncService?
    /// The messages that sync gave: the app keeps this in its settings.
    private final class Settings {
        var memory: SyncNotificationMemory?
    }

    private let settings: Settings
    private let notifications: SyncNotificationQueue
    /// The messages that gave a Mac notification: "<room> <text>".
    private(set) var shown: [String] = []
    /// The new replies in threads, which the follow rule gets.
    private(set) var replies: [String] = []
    /// The texts of replies in threads that the account does not follow.
    var notFollowed: Set<String> = []
    private var handles: [TaskHandle] = []
    private var listeners: [Task<Void, Never>] = []

    /// - Parameters:
    ///   - kind: the device. The iOS options are in use for the iPhone, also
    ///     on this Mac.
    ///   - earlier: a stopped device. The new one opens its store, as a
    ///     second launch of the app does.
    ///   - forgetsMessages: the earlier app did not remember its messages:
    ///     the first launch after the update, or a lost memory.
    init(_ user: LocalUser, _ kind: DeviceKind = .mac, after earlier: LocalDevice? = nil, forgetsMessages: Bool = false) async throws {
        self.kind = kind
        settings = forgetsMessages ? Settings() : earlier?.settings ?? Settings()
        notifications = SyncNotificationQueue(memory: settings.memory) { [settings] in settings.memory = $0 }
        folder = earlier?.folder ?? FileManager.default.temporaryDirectory.appending(path: "LocalDevice-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try #require(LocalServer.url)
        client = try await MatrixClient.configure(
            MatrixClient.builder(for: .known(url: url)).setSessionDelegate(sessionDelegate: NoSavedSession()),
            store: SqliteStoreBuilder(dataPath: folder.path, cachePath: folder.path),
            process: .app,
            platform: kind == .mac ? .macOS : .iOS
        )
        .build()
        if let earlier {
            try await client.restoreSession(session: earlier.client.session())
        } else {
            try await client.login(username: user.name, password: LocalUser.password, initialDeviceName: "local", deviceId: nil)
        }
        model = InboxStateModel(client: client, device: kind) { MergedChatDocument() }
    }

    /// Starts sync, the unread tracker, and the inbox model.
    ///
    /// - Parameter limit: the events that the server sends for each chat.
    func start(limit: UInt32 = RoomListEvents.limit) async throws {
        let service = try await client.roundSyncService(limit: limit)
        self.service = service
        model = InboxStateModel(client: client, device: kind, waitForFirstSync: { [weak self] in
            await self?.waits { $0.hasRun } ?? false
        }, mergedChats: { MergedChatDocument() })
        if kind == .mac {
            notifications.start()
            handles.append(service.roomListService().state(listener: notifications))
            await client.registerNotificationHandler(listener: notifications)
            listeners.append(Task { [weak self, client, notifications] in
                await notifications.run(.init(
                    replyArrived: { self?.replies.append("\($0.roomId) \($0.notification.text ?? "")") },
                    show: {
                        guard let text = $0.notification.text, let self else { return true }
                        if self.notFollowed.contains(text) { return false }
                        self.shown.append("\($0.roomId) \(text)")
                        return true
                    },
                    unreadCount: { try? await client.getRoom(roomId: $0)?.roomInfo().numUnreadNotifications },
                    receipts: { await client.ownReceipts(in: $0, threadRoot: $1) }
                ))
            })
        }
        let states = AsyncSDKListener<RoomListServiceState>()
        handles.append(service.roomListService().state(listener: states))
        listeners.append(states.deliver { [weak self] state in
            guard state == .running else { return }
            self?.hasRun = true
            await self?.model.refresh()
        })
        model.startWatching(tracker)
        await tracker.start(roomListService: service.roomListService())
        _ = await model.read()
        await resume()
    }

    /// Stops sync, as the iOS app does in the background.
    func pause() async {
        await service?.stop()
    }

    /// Starts sync, as `SyncStart.run(_:)` does.
    func resume() async {
        await service?.start()
    }

    func stop() async {
        tracker.stop()
        await service?.stop()
        service = nil
        handles.forEach { $0.cancel() }
        listeners.forEach { $0.cancel() }
    }

    /// Signs out and removes the store.
    func end() async {
        await stop()
        try? await client.logout()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Whether `condition` becomes true in `seconds`.
    func waits(_ seconds: Double = 20, for condition: (LocalDevice) async throws -> Bool) async rethrows -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end {
            if try await condition(self) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    /// The text of the last message that the chat list shows for `room`.
    func lastText(of room: String) async throws -> String? {
        guard case let .remote(_, _, _, _, content) = try await client.getRoom(roomId: room)?.latestEvent(),
              case let .msgLike(message) = content, case let .message(text) = message.kind
        else { return nil }
        return text.body
    }
}

/// A client with the locks of iOS needs a delegate.
private final class NoSavedSession: ClientSessionDelegate {
    private struct Unused: Error {}

    func retrieveSessionFromKeychain(userId _: String) throws -> Session {
        throw Unused()
    }

    func saveSessionInKeychain(session _: Session) {}
}

private extension MatrixRustSDK.NotificationItem {
    var text: String? {
        guard case let .timeline(event: event) = event,
              case let .messageLike(content: .roomMessage(messageType: type, inReplyToEventId: _)) = try? event.content(),
              case let .text(content: text) = type else { return nil }
        return text.body
    }
}
