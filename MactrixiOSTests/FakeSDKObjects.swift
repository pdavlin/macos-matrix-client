@testable import Core
import Foundation
import MatrixRustSDK
import Models
import XCTest

/// Fakes of the SDK objects that the chat list and a chat screen use
/// (MATRIX-305). A fake has no Rust object behind it, so it must override
/// every method that the code under test calls. The calls that change
/// something run on the main actor, because several can run at one time.

/// The SDK calls that changed something, in order, and what the fakes answer.
final class FakeSDKLog: @unchecked Sendable {
    struct NoNetwork: Error {}

    var calls: [String] = []
    /// The calls that fail, by the start of their text in `calls`.
    var failing: Set<String> = []
    var modes: [String: RoomNotificationMode] = [:]
    /// The account data by event type.
    var accountData: [String: String] = [:]
    /// The account data events that were written, in order.
    var accountDataWrites: [String] = []
    /// MATRIX-326: the focus of each timeline that a fake room built, in
    /// order.
    var timelineFocuses: [TimelineFocus] = []
    /// MATRIX-336: the build focus of the timeline of each `.read` or
    /// `.readPrivate` receipt that a fake timeline sent, in order.
    var readReceiptFocuses: [TimelineFocus] = []
    /// MATRIX-253: the saved composer drafts by room ID, then thread root
    /// ("" for the room timeline), and the draft writes, in order.
    var drafts: [String: [String: ComposerDraft]] = [:]
    var draftWrites: [String] = []

    /// The most calls that ran at one time.
    var mostAtOneTime = 0
    private var running = 0

    /// One call to the server. The others can start while it waits.
    @MainActor
    func call(_ text: String) async throws {
        running += 1
        mostAtOneTime = max(mostAtOneTime, running)
        for _ in 0 ..< 10 {
            await Task.yield()
        }
        running -= 1
        if failing.contains(where: { text.hasPrefix($0) }) { throw NoNetwork() }
        calls.append(text)
    }
}

final class FakeSDKClient: Client, @unchecked Sendable {
    nonisolated(unsafe) var log: FakeSDKLog!
    nonisolated(unsafe) var rooms: [String: FakeSDKRoom] = [:]

    /// A signed-in client with no store and no server, as in
    /// `SyncStartTests`. It knows `rooms`.
    @MainActor
    static func makeClient(
        _ rooms: [FakeSDKRoom],
        log: FakeSDKLog,
        syncRuns: @escaping @MainActor () -> Bool = { true }
    ) async throws -> MatrixClient {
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
        let fake = FakeSDKClient(unsafeFromHandle: sdkClient.uniffiCloneHandle())
        fake.log = log
        fake.rooms = Dictionary(uniqueKeysWithValues: rooms.map { ($0.roomID, $0) })
        let client = await MatrixClient(storeID: "FakeSDKClient-\(UUID())", storePassphrase: "", client: fake)
        // Not the keychain of the test host.
        client.removeSavedSession = {}
        client.lowPriorityMute = LowPriorityMuteController(client: fake, waitForCurrentStore: { syncRuns() }, waitForSync: {})
        return client
    }

    override func getRoom(roomId: String) throws -> MatrixRustSDK.Room? {
        rooms[roomId]
    }

    override func getNotificationSettings() async -> NotificationSettings {
        let settings = FakeSDKSettings(noHandle: .init())
        settings.log = log
        return settings
    }

    @MainActor
    override func accountData(eventType: String) async throws -> String? {
        log.accountData[eventType]
    }

    @MainActor
    override func setAccountData(eventType: String, content: String) async throws {
        log.accountData[eventType] = content
        log.accountDataWrites.append(eventType)
    }

    override func trackRecentlyVisitedRoom(room _: String) async throws {}
}

private final class FakeSDKSettings: NotificationSettings, @unchecked Sendable {
    nonisolated(unsafe) var log: FakeSDKLog!

    @MainActor
    override func getUserDefinedRoomNotificationMode(roomId: String) async throws -> RoomNotificationMode? {
        log.modes[roomId]
    }

    @MainActor
    override func setRoomNotificationMode(roomId: String, mode: RoomNotificationMode) async throws {
        try await log.call(mode == .mute ? "mute \(roomId)" : "all \(roomId)")
        log.modes[roomId] = mode
    }

    @MainActor
    override func unmuteRoom(roomId: String, isEncrypted _: Bool, isOneToOne _: Bool) async throws {
        try await log.call("unmute \(roomId)")
        log.modes[roomId] = nil
    }
}

final class FakeSDKRoom: MatrixRustSDK.Room, @unchecked Sendable {
    nonisolated(unsafe) var roomID = ""
    nonisolated(unsafe) var log: FakeSDKLog!
    nonisolated(unsafe) var isLowPriority = false
    nonisolated(unsafe) var isMarkedUnread = false
    nonisolated(unsafe) var isFavourite = false

    convenience init(_ roomID: String, _ log: FakeSDKLog, isLowPriority: Bool = false, isMarkedUnread: Bool = false) {
        self.init(noHandle: .init())
        self.roomID = roomID
        self.log = log
        self.isLowPriority = isLowPriority
        self.isMarkedUnread = isMarkedUnread
    }

    // MARK: Changes

    /// MATRIX-326: Round does not call it (its receipt is unthreaded). The
    /// call shows in the log and fails the test (MATRIX-336).
    @MainActor
    override func markAsRead(receiptType _: ReceiptType) async throws {
        XCTFail("Room.markAsRead sends an unthreaded receipt")
        try await log.call("unthreaded read \(roomID)")
    }

    /// MATRIX-255: the receipt of a notification's Mark as Read. An
    /// unthreaded `.read` fails the test (MATRIX-336).
    @MainActor
    override func sendSingleReceipt(receiptType: ReceiptType, thread: ReceiptThread, eventId: String) async throws {
        if receiptType != .fullyRead, thread == .unthreaded {
            XCTFail("an unthreaded .read receipt on \(eventId)")
        }
        try await log.call("receipt \(roomID) \(thread) \(eventId)")
    }

    @MainActor
    override func setUnreadFlag(newValue: Bool) async throws {
        try await log.call("flag \(roomID) \(newValue)")
        isMarkedUnread = newValue
    }

    /// As the SDK does, the favourite tag removes the low priority tag.
    @MainActor
    override func setIsFavourite(isFavourite: Bool, tagOrder _: Double?) async throws {
        try await log.call("favourite \(roomID) \(isFavourite)")
        self.isFavourite = isFavourite
        if isFavourite { isLowPriority = false }
    }

    @MainActor
    override func setIsLowPriority(isLowPriority: Bool, tagOrder _: Double?) async throws {
        try await log.call("lowPriority \(roomID) \(isLowPriority)")
        self.isLowPriority = isLowPriority
    }

    // MARK: Reads

    override func id() -> String {
        roomID
    }

    override func displayName() -> String? {
        roomID
    }

    override func avatarUrl() -> String? {
        nil
    }

    override func topic() -> String? {
        nil
    }

    override func isSpace() -> Bool {
        false
    }

    override func membership() -> MatrixRustSDK.Membership {
        .joined
    }

    override func ownUserId() -> String {
        "@dev:example.org"
    }

    override func isEncrypted() async -> Bool {
        false
    }

    override func encryptionState() -> MatrixRustSDK.EncryptionState {
        .notEncrypted
    }

    override func isSendQueueEnabled() -> Bool {
        true
    }

    override func latestEvent() async -> LatestEventValue {
        .none
    }

    override func subscribeToRoomInfoUpdates(listener _: RoomInfoListener) -> TaskHandle {
        FakeSDKTaskHandle(noHandle: .init())
    }

    override func subscribeToTypingNotifications(listener _: TypingNotificationsListener) -> TaskHandle {
        FakeSDKTaskHandle(noHandle: .init())
    }

    override func typingNotice(isTyping _: Bool) async throws {}
    override func getPowerLevels() async throws -> RoomPowerLevels {
        throw FakeSDKLog.NoNetwork()
    }

    override func membersNoSync() async throws -> RoomMembersIterator {
        throw FakeSDKLog.NoNetwork()
    }

    override func members() async throws -> RoomMembersIterator {
        throw FakeSDKLog.NoNetwork()
    }

    @MainActor
    override func loadComposerDraft(threadRoot: String?) async throws -> ComposerDraft? {
        log.drafts[roomID]?[threadRoot ?? ""]
    }

    /// MATRIX-253: writes "save <room> <thread root or -> <type> <text>".
    @MainActor
    override func saveComposerDraft(draft: ComposerDraft, threadRoot: String?) async throws {
        let type = switch draft.draftType {
        case .newMessage: "new"
        case let .reply(eventId): "reply(\(eventId))"
        case let .edit(eventId): "edit(\(eventId))"
        }
        log.draftWrites.append("save \(roomID) \(threadRoot ?? "-") \(type) \(draft.plainText)")
        log.drafts[roomID, default: [:]][threadRoot ?? ""] = draft
    }

    @MainActor
    override func clearComposerDraft(threadRoot: String?) async throws {
        log.draftWrites.append("clear \(roomID) \(threadRoot ?? "-")")
        log.drafts[roomID]?[threadRoot ?? ""] = nil
    }

    override func fetchThreadSubscription(threadRootEventId _: String) async throws -> ThreadSubscription? {
        nil
    }

    /// MATRIX-255, MATRIX-326: the events in the store of the room, with
    /// the root of their thread or nil. Each call of
    /// `timelineWithConfiguration` for a send-only timeline (one that
    /// reports no decryption failures: Mark as Read and the notification
    /// lookup) logs the focus and returns a new timeline with that focus and
    /// these events (MATRIX-336), so a receipt shows the focus of the
    /// timeline that sent it. A view's timeline (`LiveTimeline`, which
    /// reports them) gets `NoNetwork`, because the fake has no listener and
    /// no pagination.
    nonisolated(unsafe) var storedEvents: [String: String?] = [:]

    @MainActor
    override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws -> Timeline {
        guard !configuration.reportUtds else { throw FakeSDKLog.NoNetwork() }
        log.timelineFocuses.append(configuration.focus)
        let timeline = FakeSDKTimeline(roomID: roomID, log: log, focus: configuration.focus)
        timeline.storedEvents = storedEvents
        return timeline
    }

    @MainActor
    override func roomInfo() async throws -> MatrixRustSDK.RoomInfo {
        RoomInfo(
            id: roomID, encryptionState: .notEncrypted, creators: nil, displayName: nil, rawName: nil, topic: nil,
            avatarUrl: nil, isDirect: false, isDm: false, isPublic: nil, isSpace: false, successorRoom: nil,
            isFavourite: isFavourite, isLowPriority: isLowPriority, canonicalAlias: nil, alternativeAliases: [],
            membership: .joined, inviter: nil, heroes: [], activeMembersCount: 3, invitedMembersCount: 0,
            joinedMembersCount: 3, activeServiceMembersCount: 0, serviceMembers: [], highlightCount: 0,
            notificationCount: 0, cachedUserDefinedNotificationMode: nil, hasRoomCall: false,
            activeRoomCallParticipants: [], activeRoomCallConsensusIntent: .none, isMarkedUnread: isMarkedUnread,
            numUnreadMessages: 0, numUnreadNotifications: 0, numUnreadMentions: 0, fullyReadEventId: nil,
            pinnedEventIds: [], joinRule: nil, historyVisibility: .joined, powerLevels: nil, roomVersion: nil,
            privilegedCreatorsRole: false
        )
    }
}

/// MATRIX-255, MATRIX-326: a room's timeline. Its Mark as Read logs
/// "read <room>", and it finds the events that it loaded from the store.
///
/// MATRIX-336: it has the focus that it was built with. A `.read` or
/// `.readPrivate` receipt logs that focus in `readReceiptFocuses`. A focus
/// that `TimelineReadReceiptRule.sendsReadReceipt(through:)` refuses logs
/// "refused read <room>" and fails the test. A timeline made with no focus
/// has a refused one (`.pinnedEvents`), so it cannot pass by default.
final class FakeSDKTimeline: MatrixRustSDK.Timeline, @unchecked Sendable {
    private struct NotInTheStore: Error {}

    nonisolated(unsafe) var roomID = ""
    nonisolated(unsafe) var log: FakeSDKLog!
    nonisolated(unsafe) var focus: TimelineFocus = .pinnedEvents
    /// The events in the store, with the root of their thread or nil.
    nonisolated(unsafe) var storedEvents: [String: String?] = [:]

    convenience init(roomID: String, log: FakeSDKLog, focus: TimelineFocus) {
        self.init(noHandle: .init())
        self.roomID = roomID
        self.log = log
        self.focus = focus
    }

    @MainActor
    override func markAsRead(receiptType: ReceiptType) async throws {
        try await log.call(receiptCall(receiptType, "read \(roomID)"))
    }

    @MainActor
    override func sendReadReceipt(receiptType: ReceiptType, eventId: String) async throws {
        try await log.call(receiptCall(receiptType, "read \(roomID) \(eventId)"))
    }

    /// The log text of a receipt: `text` for `.fullyRead` and for a focus
    /// that the rule allows, else "refused " before it, with a test
    /// failure.
    @MainActor
    private func receiptCall(_ receiptType: ReceiptType, _ text: String) -> String {
        guard receiptType != .fullyRead else { return text }
        log.readReceiptFocuses.append(focus)
        guard TimelineReadReceiptRule.sendsReadReceipt(through: focus.receiptFocus) else {
            XCTFail("a .read receipt through a timeline with focus \(focus), which the rule refuses")
            return "refused \(text)"
        }
        return text
    }

    override func getEventTimelineItemByEventId(eventId: String) async throws -> MatrixRustSDK.EventTimelineItem {
        guard let threadRoot = storedEvents[eventId] else { throw NotInTheStore() }
        return MatrixRustSDK.EventTimelineItem(
            isRemote: true,
            eventOrTransactionId: .eventId(eventId: eventId),
            sender: "@alice:example.org",
            senderProfile: .unavailable,
            forwarder: nil,
            forwarderProfile: nil,
            isOwn: false,
            isEditable: false,
            content: .msgLike(content: MsgLikeContent(kind: .redacted, inReplyTo: nil, threadRoot: threadRoot, threadSummary: nil)),
            reactions: [],
            eventTypeRaw: nil,
            timestamp: 1_700_000_000_000,
            localSendState: nil,
            editSendState: nil,
            redactionSendState: nil,
            redactionReason: nil,
            localCreatedAt: nil,
            readReceipts: [:],
            origin: nil,
            canBeRepliedTo: true,
            lazyProvider: LazyTimelineItemProvider(noHandle: .init())
        )
    }
}

private final class FakeSDKTaskHandle: TaskHandle, @unchecked Sendable {
    override func cancel() {}
    override func isFinished() -> Bool {
        true
    }
}

/// The room list's entries: each page is one call of `addPage`.
final class FakeSDKRoomEntries: RoomListEntriesWithDynamicAdaptersResult, @unchecked Sendable {
    nonisolated(unsafe) var pages: FakeSDKRoomPages!

    override func controller() -> RoomListDynamicEntriesController {
        pages
    }

    override func entriesStream() -> TaskHandle {
        FakeSDKTaskHandle(noHandle: .init())
    }
}

final class FakeSDKRoomPages: RoomListDynamicEntriesController, @unchecked Sendable {
    nonisolated(unsafe) var addPage: @MainActor () -> Void = {}

    override func addOnePage() {
        MainActor.assumeIsolated { addPage() }
    }

    override func setFilter(kind _: RoomListEntriesDynamicFilterKind) -> Bool {
        true
    }
}
