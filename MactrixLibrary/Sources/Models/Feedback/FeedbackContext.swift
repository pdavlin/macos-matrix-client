import Foundation

/// What the app showed when the user opened the feedback form (MATRIX-331):
/// the `context` of `POST /round/v1/feedback`.
///
/// Content rule (metadata only): IDs and enumerated values, never a name or
/// a text. A field is an `AnalyticsID` or an enum, so no call site can put
/// free text here.
public struct FeedbackContext: Equatable, Sendable {
    /// The screen in front.
    public enum Screen: String, CaseIterable, Sendable {
        /// The chat list, with no chat open.
        case chatList = "chat_list"
        case room
        case mergedChat = "merged_chat"
        /// iOS: a thread over its room.
        case thread
        case settings
        case newChat = "new_chat"
        case newRoom = "new_room"
        case roomPreview = "room_preview"
        case userProfile = "user_profile"
        /// A window of the app that has no window state.
        case other
    }

    /// The rail selection of the chat list.
    public enum Rail: String, CaseIterable, Sendable {
        case inbox, space, label
    }

    /// iOS: the horizontal size class of the window.
    public enum SizeClass: String, CaseIterable, Sendable {
        case compact, regular
    }

    /// Mac: the kind of the key window.
    public enum Window: String, CaseIterable, Sendable {
        case main
        /// A single-room window (MATRIX-116).
        case room
        case other
    }

    public var screen: Screen
    /// The open room, or on the Mac the room of the open thread panel.
    public var roomID: AnalyticsID?
    /// The root event of the open thread: the thread screen on iOS, the
    /// thread panel of the inspector on the Mac.
    public var threadRootID: AnalyticsID?
    public var filter: ChatListFilter?
    public var rail: Rail?
    /// The selected space, when `rail` is `space`. A label has no ID here:
    /// only a space has a Matrix ID.
    public var spaceID: AnalyticsID?
    public var sizeClass: SizeClass?
    public var window: Window?
    public var syncState: AnalyticsEvent.SyncState?

    public init(
        screen: Screen,
        roomID: AnalyticsID? = nil,
        threadRootID: AnalyticsID? = nil,
        filter: ChatListFilter? = nil,
        rail: ChatListRailFilter? = nil,
        sizeClass: SizeClass? = nil,
        window: Window? = nil,
        syncState: AnalyticsEvent.SyncState? = nil
    ) {
        self.screen = screen
        self.roomID = roomID
        self.threadRootID = threadRootID
        self.filter = filter
        switch rail {
        case nil:
            self.rail = nil
        case .inbox:
            self.rail = .inbox
        case let .space(id):
            self.rail = .space
            spaceID = AnalyticsID(id)
        case .label:
            self.rail = .label
        }
        self.sizeClass = sizeClass
        self.window = window
        self.syncState = syncState
    }

    /// The flat object of the API. A field with no value is left out.
    public var props: [String: AnalyticsValue] {
        let all: [String: AnalyticsValue] = [
            "screen": .raw(screen),
            "room_id": roomID.map { .string($0.rawValue) } ?? .null,
            "thread_root_id": threadRootID.map { .string($0.rawValue) } ?? .null,
            "filter": .raw(filter),
            "rail": .raw(rail),
            "space_id": spaceID.map { .string($0.rawValue) } ?? .null,
            "size_class": .raw(sizeClass),
            "window": .raw(window),
            "sync_state": .raw(syncState),
        ]
        return all.filter { $0.value != .null }
    }
}
