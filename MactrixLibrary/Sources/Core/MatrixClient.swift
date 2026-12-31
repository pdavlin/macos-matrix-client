import AsyncAlgorithms
import Foundation
import MatrixRustSDK
import Models
import OSLog
import Security
import SwiftUI
import Tokens
import UI
import UniformTypeIdentifiers
import UserNotifications
import Utils

// The SDK delegate's conformance is here and its methods are in
// MatrixClient+Listeners.swift: the delegate is Sendable, and Swift wants a
// Sendable conformance in the file of the class (MATRIX-308).
@MainActor @Observable
public class MatrixClient: MatrixRustSDK.ClientDelegate {
    public let storeID: String
    public let storePassphrase: String
    /// MATRIX-309: the keychain of the session delegate. A client that ended
    /// or that a sign-in replaced writes nothing over the saved session.
    let keychainGate: SessionKeychainGate
    /// The SDK client of the session. `reset()` sets it to nil, so that the
    /// SDK client is gone before the store is removed.
    ///
    /// MATRIX-309: a normal optional, not `ClientProtocol!`. A view can run
    /// after a sign-out, and an implicit unwrap then stopped the app. Read it
    /// one time before the first wait (`liveClient()` or `guard let`), and
    /// check `sessionHasEnded` after each wait before a write to the screen.
    public var client: ClientProtocol?

    public var rooms: [SidebarRoom] = []
    /// MATRIX-305: when `markAsUnread(roomIds:)` last set the flag of a room
    /// on this device, for `clearUnreadFlag(roomIds:openedAt:)`.
    @ObservationIgnored var markedUnread: [String: ContinuousClock.Instant] = [:]

    public var spaceService: LiveSpaceService? // optional, not IUO: reset() nils it before AppState detaches the client (MATRIX-51)

    /// MATRIX-304: the stores that did not exist when a restore of this
    /// process began. See `attemptRestore()`.
    static var storesMissingAtRestore: Set<String> = []
    /// MATRIX-304: the stores that a sign-in of this process made. A restore
    /// never removes one as an orphan, also when the sign-in did not end. The
    /// next launch does.
    static var storesOfSignIns: Set<String> = []

    /// Internal, not private: `reset()` in `MatrixClient+Sync.swift` cancels it.
    var clientDelegateHandle: TaskHandle?
    public var authenticationFailed: Bool = false
    /// MATRIX-323: whether the rejected token was a soft logout. The server
    /// then keeps the device, so `reset()` keeps the store, its keys, and the
    /// saved session, and does not log out.
    var softLogout = false
    /// MATRIX-304: whether `reset()` was called. It sets `client` to nil only
    /// at its end.
    var resetHasBegun = false
    /// MATRIX-330: the app did not use this restored client
    /// (`endUnusedRestore()`). Analytics never connects for it.
    var restoreIsUnused = false
    /// MATRIX-304: whether this session is over: the homeserver rejected the
    /// token, or a sign-out began. Nothing may start for it.
    public var sessionHasEnded: Bool { resetHasBegun || authenticationFailed || client == nil }

    /// MATRIX-309: the error of a call for a session that ended.
    public struct SessionEnded: LocalizedError {
        public init() {}
        public var errorDescription: String? { "The session ended." }
    }

    /// MATRIX-309: the SDK client, or `SessionEnded` when the session ended
    /// or its sign-out began.
    public func liveClient() throws -> ClientProtocol {
        guard let client, !sessionHasEnded else { throw SessionEnded() }
        return client
    }

    /// `reset()` deletes the saved session with it. A test replaces it, so
    /// that it does not clear a real keychain.
    @ObservationIgnored var removeSavedSession: () throws -> Void = { try AppKeychain().removeAll() }

    public let notifications: MatrixNotifications = .init()

    /// MATRIX-119: the Dock badge and the account-wide unread chat count.
    public let dockBadge = DockBadgeController()

    /// The account's recent emoji for this session (MATRIX-111). See
    /// `MatrixClient+RecentEmoji.swift`.
    public let recentEmojis = RecentEmojiStore()

    /// MATRIX-155: the custom emoji of the open chats' workspaces. See
    /// `MatrixClient+ImagePacks.swift`.
    public let imagePacks = ImagePackStore()

    /// MATRIX-163: the account's global profile avatar, an `mxc://` URL. The
    /// one value every own avatar draws from. See
    /// `MatrixClient+OwnProfile.swift`.
    public internal(set) var ownAvatarUrl: String?

    /// MATRIX-165: the avatar of the user's own bridge ghost, by workspace.
    /// See `MatrixClient+OwnServiceProfile.swift`.
    public let ownServiceAvatars = OwnServiceAvatarStore()

    /// MATRIX-224: the saved composer drafts, for the "Draft:" row prefix
    /// and the Drafts list filter.
    public let composerDrafts = ChatListDraftsModel()

    /// MATRIX-224: the typing state of the chat-list rows on the screen.
    public let chatListTyping = ChatListTypingModel()

    public init(userSession: UserSession) async throws {
        storeID = userSession.storeID
        storePassphrase = userSession.storePassphrase
        keychainGate = SessionKeychainGate(storeID: userSession.storeID)
        restoreSpaceLaunchCache()

        let sdkClient = try await Self.clientBuilder(
            homeserver: .known(url: userSession.homeserverURL),
            storeId: storeID,
            storePassphrase: storePassphrase
        )
        .setSessionDelegate(sessionDelegate: self)
        .build()
        client = sdkClient

        spaceService = await LiveSpaceService(spaceService: sdkClient.spaceService())
        followJoinedSpaces()
        claimSharedState()
        clientDelegateHandle = try? sdkClient.setDelegate(delegate: self)
        await installUtdHook()
    }

    public init(storeID: String, storePassphrase: String, client: ClientProtocol) async {
        self.storeID = storeID
        self.storePassphrase = storePassphrase
        keychainGate = SessionKeychainGate(storeID: storeID)
        self.client = client
        restoreSpaceLaunchCache()

        spaceService = await LiveSpaceService(spaceService: client.spaceService())
        followJoinedSpaces()
        claimSharedState()
        clientDelegateHandle = try? client.setDelegate(delegate: self)
        await installUtdHook()
    }

    /// MATRIX-309: the session that set the objects of the process last:
    /// the music link titles, the fetched link previews (MATRIX-341), thread
    /// follow, and the Mac notification center's delegate.
    weak static var sharedStateOwner: MatrixClient?

    /// MATRIX-309: gives the objects of the process to this session. The
    /// init calls it. A sign-in calls it again when the client of another
    /// session was built after this one (`AppState`).
    func claimSharedState() {
        configureMusicLinkTitles()
        configureFetchedLinkPreviews()
        configureThreadFollow()
        #if os(macOS)
            // The init of `MatrixNotifications` set it too. It is weak.
            UNUserNotificationCenter.current().delegate = notifications
        #endif
        Self.sharedStateOwner = self
    }

    /// MATRIX-170: the last session's space data, before any SDK answer, so
    /// the rail, the workspace icons and a restored space filter are right
    /// in the first frame.
    private func restoreSpaceLaunchCache() {
        roomAccounts.restore(cacheFile: SpaceLaunchCache.file(in: URL.sessionCaches(for: storeID)))
    }

    /// MATRIX-170: the live list of joined spaces replaces the cached list.
    private func followJoinedSpaces() {
        guard let spaceService else { return }
        roomAccounts.attach(spaces: spaceService)
    }

    /// Installs the UTD reporter at client creation, before any view code can
    /// run. Timelines configured with `reportUtds: true` fail to build if no
    /// hook is set, and a warm-store launch resolves a room (restored
    /// selection, or a fast click) before `startSync()` runs — ordering the
    /// hook inside `startSync` left that window open (MATRIX-61; previously
    /// MATRIX-55/56). UniFFI's handle map owns the delegate once it is
    /// lowered, so the reporter needs no strong reference here. The SDK errors
    /// if a delegate is already set, which is why this lives in the
    /// once-per-client init path and not somewhere a view can re-enter.
    private func installUtdHook() async {
        guard let client else { return }
        do {
            try await client.setUtdDelegate(utdDelegate: UtdReporter())
        } catch {
            Logger.matrixClient.error("failed to set UTD delegate: \(String(describing: error), privacy: .public)")
        }
    }

    public var syncService: SyncService?
    public internal(set) var syncState: SyncServiceState = .terminated
    /// MATRIX-237: whether the sync service sent `running` at least once.
    /// After that, `idle` means that sync stopped, not that it connects.
    public internal(set) var syncHasRun = false
    /// MATRIX-237: whether the last `startSync()` threw. The sync state
    /// can then stay `idle` with no service that runs.
    public internal(set) var syncStartFailed = false
    /// The sidebar's sync line for the current sync state.
    public var syncStatusLine: SyncStatusLine {
        SyncStatusLine(state: syncState, hasRun: syncHasRun, startFailed: syncStartFailed)
    }

    public var roomListService: RoomListService?
    public var roomListServiceState: RoomListServiceState?
    /// MATRIX-313: when the request of each room list answer started.
    @ObservationIgnored var roomListRequestTime = SyncRequestTime()
    /// MATRIX-297: whether the room list reported `running` at least once.
    /// After that, an empty list means "no rooms", also while sync restarts.
    public internal(set) var roomListHasRun = false
    public var showRoomSyncIndicator: RoomListServiceSyncIndicator?
    public var ignoredUserIds: [String] = []

    // Internal, not private: `startSync()` and `reset()` in `MatrixClient+Sync.swift`
    // set and cancel these handles.
    @ObservationIgnored var roomEntriesTask: Task<Void, Never>?
    @ObservationIgnored var roomListSubscription: RoomListSubscription?
    /// MATRIX-310: the pages of `roomListSubscription` that the Mac asked
    /// for.
    @ObservationIgnored var roomListPager: RoomListPager?
    /// MATRIX-310: the SDK's count of the rooms, for `roomListPager`.
    @ObservationIgnored var roomListLoadingStateHandle: TaskHandle?
    @ObservationIgnored var roomListServiceStateHandle: TaskHandle?
    /// MATRIX-317: the state tells the Mac notifications that an answer ended.
    @ObservationIgnored var syncNotificationStateHandle: TaskHandle?
    /// The SDK client has the listener of the Mac notifications.
    @ObservationIgnored var hasSyncBanners = false
    @ObservationIgnored var syncIndicatorHandle: TaskHandle?
    @ObservationIgnored var syncStateHandle: TaskHandle?
    /// MATRIX-330: the time of the last sync state, for `sync.state`.
    @ObservationIgnored var syncStateSince: ContinuousClock.Instant?
    /// MATRIX-330: the analytics connection of this session
    /// (`connectAnalytics()`), or nil.
    @ObservationIgnored var analyticsConnectionID: UUID?
    @ObservationIgnored var verificationStateHandle: TaskHandle?
    @ObservationIgnored var recoveryStateHandle: TaskHandle?
    @ObservationIgnored var ignoredUsersHandle: TaskHandle?
    /// MATRIX-237: the tasks that apply the SDK listener values above, in
    /// order. See `AsyncSDKListener.deliver(to:)`.
    @ObservationIgnored var listenerTasks: [Task<Void, Never>] = []
    /// MATRIX-309: the pauses between the tries of the session
    /// verification controller (`RetryUntilReady`). A test makes them short.
    @ObservationIgnored var verificationControllerPauses: [Duration] = [1, 2, 4, 8, 15, 30].map { .seconds($0) }
    /// MATRIX-309: the sync start that runs now. A second `startSync()`
    /// waits for it.
    @ObservationIgnored var syncStartTask: Task<Void, Error>?
    /// MATRIX-237: whether `syncService` was started. A second `startSync()`
    /// then restarts it and does not build a second service.
    @ObservationIgnored var syncServiceStarted = false

    /// The latest session verification request received by another client
    public var sessionVerificationRequest: SessionVerificationRequestDetails?
    public var sessionVerificationData: MatrixRustSDK.SessionVerificationData?
    public var verificationState: VerificationState?

    /// S-24: `UserIdentity.hasVerificationViolation()` for the account's own user.
    public var hasIdentityViolation: Bool = false
    /// S-24: `UserIdentity.wasPreviouslyVerified()` for the account's own user.
    public var wasPreviouslyVerified: Bool = false

    /// Whether secret storage exists on the server, and whether this device
    /// can read it. Drives the recovery UI — see `RecoveryProgress`.
    ///
    /// Reads `.unknown` until the first sync settles, so a view must treat
    /// `.unknown` as "not yet known" rather than "nothing to do".
    public var recoveryState: RecoveryState = .unknown

    public var notificationClient: NotificationClient?

    /// MATRIX-77: the account's chat labels. Created when sync starts.
    public var labels: LabelsModel?

    /// MATRIX-140: the account's merged chats. Created when sync starts,
    /// refreshed on the same triggers as `labels`.
    public var mergedChats: MergedChatsModel?

    /// MATRIX-206: the account's inbox states (archived, snoozed, reminders).
    public var inbox: InboxStateModel?
    /// MATRIX-208: the account's bookmarked messages. Created when sync
    /// starts, refreshed on the same triggers as `labels`.
    public var bookmarks: BookmarksModel?
    /// MATRIX-212: the account's scheduled messages (Send Later). Created
    /// when sync starts, refreshed on the same triggers as `labels`.
    public var scheduledMessages: ScheduledMessagesModel?
    /// MATRIX-262: the account's reaction use by room, which ranks the quick
    /// reactions. Created when sync starts, refreshed on the same triggers
    /// as `labels`. See `MatrixClient+QuickReactions.swift`.
    public var reactionUsage: ReactionUsageStore?
    /// MATRIX-273: the server mute of Low Priority rooms. Created when sync
    /// starts. Its reconcile runs on the Mac only.
    public var lowPriorityMute: LowPriorityMuteController?

    /// MATRIX-147: the space names that tell merged-chat members apart.
    public let roomAccounts = RoomAccountNames()

    /// MATRIX-67: the chat-list filter the sidebar last chose.
    ///
    /// The entries controller belongs to the client, not to a window, so the
    /// sidebar re-applies its window's choice whenever that window becomes
    /// active, and the most recently active window's filter is the one shown.
    @ObservationIgnored public private(set) var chatListFilter: ChatListFilter = .inbox

    /// MATRIX-77: the rooms of the label the sidebar last selected, or nil
    /// for the Inbox. Applied with `chatListFilter`, per client like it.
    @ObservationIgnored public private(set) var chatListLabelRooms: [String]?

    /// Applies `filter`, narrowed to `labelRooms` when a label is selected,
    /// to the room-list entries. A no-op when it is already applied: every
    /// `setFilter` resets the list, and each reset re-fetches every row's
    /// room info and latest event.
    public func setChatListFilter(_ filter: ChatListFilter, labelRooms: [String]? = nil) {
        guard filter != chatListFilter || labelRooms != chatListLabelRooms else { return }
        chatListFilter = filter
        chatListLabelRooms = labelRooms
        // Before `startSync()` there is no handle yet; it picks up
        // `chatListFilter` when it creates one.
        guard let controller = roomListSubscription?.controller else { return }
        if !controller.setFilter(kind: filter.roomListFilter(labelRooms: labelRooms)) {
            Logger.matrixClient.error("room list rejected filter \(filter.rawValue, privacy: .public)")
        }
    }

    /// MATRIX-247: shows one more page of the room-list entries (a page is
    /// `RoomListPages.pageSize` rooms). The SDK's dynamic adapters raise the
    /// list's limit by one page (`addOnePage`). The iOS chat list calls it
    /// when its last row shows. Before `startSync()` it does nothing.
    public func loadMoreRooms() {
        roomListSubscription?.controller.addOnePage()
    }

    public func isUserIgnored(_ userId: String) -> Bool {
        ignoredUserIds.contains(userId)
    }
}
