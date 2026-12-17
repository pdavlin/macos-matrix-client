@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing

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

    func react(_ key: String, to event: String, in room: String) async throws {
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

/// An SDK client of a local user with the app's options and its own store.
/// It saves no session, so it does not touch the keychain.
@MainActor
final class LocalDevice {
    let client: Client
    let folder: URL
    private(set) var model: InboxStateModel
    private(set) var tracker = UnreadChatsTracker()
    private(set) var hasRun = false
    private var service: SyncService?
    private var stateHandle: TaskHandle?
    private var listener: Task<Void, Never>?

    /// - Parameters:
    ///   - earlier: a stopped device. The new one opens its store, as a
    ///     second launch of the app does.
    init(_ user: LocalUser, after earlier: LocalDevice? = nil) async throws {
        folder = earlier?.folder ?? FileManager.default.temporaryDirectory.appending(path: "LocalDevice-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try #require(LocalServer.url)
        client = try await MatrixClient.configure(
            MatrixClient.builder(for: .known(url: url)),
            store: SqliteStoreBuilder(dataPath: folder.path, cachePath: folder.path),
            process: .app
        )
        .build()
        if let earlier {
            try await client.restoreSession(session: earlier.client.session())
        } else {
            try await client.login(username: user.name, password: LocalUser.password, initialDeviceName: "local", deviceId: nil)
        }
        model = InboxStateModel(client: client, device: .mac) { MergedChatDocument() }
    }

    /// Starts sync, the unread tracker, and the inbox model.
    func start() async throws {
        let service = try await client.syncService().withOfflineMode().finish()
        self.service = service
        model = InboxStateModel(client: client, device: .mac, waitForFirstSync: { [weak self] in
            await self?.waits { $0.hasRun } ?? false
        }, mergedChats: { MergedChatDocument() })
        let states = AsyncSDKListener<RoomListServiceState>()
        stateHandle = service.roomListService().state(listener: states)
        listener = states.deliver { [weak self] state in
            guard state == .running else { return }
            self?.hasRun = true
            await self?.model.refresh()
        }
        model.startWatching(tracker)
        await tracker.start(roomListService: service.roomListService())
        _ = await model.read()
        await service.start()
    }

    func stop() async {
        tracker.stop()
        await service?.stop()
        service = nil
        stateHandle?.cancel()
        listener?.cancel()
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
