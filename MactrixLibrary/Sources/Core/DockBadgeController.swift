#if os(macOS)
    import AppKit
#endif
import Foundation
import MatrixRustSDK
import Models
import Observation
import OSLog
#if os(iOS)
    import UserNotifications
#endif

/// Keeps the Dock icon's badge (macOS, MATRIX-119) or the app icon's badge
/// (iOS, MATRIX-244) equal to the number of unread chats.
///
/// `MatrixClient` owns one for the client's life: `startSync()` calls
/// `start(roomListService:labels:)`, and `reset()` (sign-out) calls `stop()`.
///
/// On iOS the badge goes to `UNUserNotificationCenter.setBadgeCount`, and
/// the count's chats go to the App Group (`AppIconBadgeStore`) for the
/// Notification Service Extension. iOS stops sync in the background
/// (MATRIX-242), so the badge keeps its last value there, and the extension
/// adds the chats of new pushes. The iOS app calls `reapply()` when a scene
/// becomes active, because a push can change the icon badge while the
/// count here does not change.
///
/// The count is read inside Observation tracking: when the tracker publishes
/// or the labels change, the badge is computed again. The Settings switch
/// lives in `UserDefaults`, which Observation does not see, so the controller
/// also listens for `UserDefaults.didChangeNotification`; turning the switch
/// off clears the badge at once.
///
/// The counting rule is not here: see `DockBadge`.
@MainActor
public final class DockBadgeController {
    /// The unread state of every non-space room.
    public let unreadChats = UnreadChatsTracker()

    private let settingsStore: UserDefaults
    /// Weak: `MatrixClient` owns the labels model.
    private weak var labels: LabelsModel?

    private var isRunning = false
    /// Increases with each `stop()`. A `start` that was waiting for the room
    /// list when sign-out stopped the controller does not turn it back on.
    private var stopCount = 0
    /// Increases with each tracking pass. A change callback from an older
    /// pass is ignored, so a refresh from the defaults listener does not
    /// leave a second live tracking pass behind.
    private var trackingGeneration = 0
    /// The label last written to the Dock tile. `.none` before the first
    /// write; `.some(nil)` means "no badge".
    private var appliedLabel: String??
    /// MATRIX-244: the snapshot last written for the extension. `.none`
    /// before the first write; `.some(nil)` means "no snapshot".
    private var appliedSnapshot: AppIconBadgeSnapshot??
    private var defaultsObserver: (any NSObjectProtocol)?

    /// MATRIX-144: the account's merged chats. A merged chat counts once,
    /// however many members are unread
    /// (`DockBadge.unreadChatCount(_:labelMutedRoomIds:mergedChats:)`).
    /// Defaults to no merges, which counts as before MATRIX-144; the M2.5
    /// integration story sets it to the merged-chats model's document.
    ///
    /// Read inside Observation tracking, so a closure that reads an
    /// `@Observable` property recomputes the badge when it changes. Setting
    /// it recomputes the badge at once.
    public var mergedChats: @MainActor () -> MergedChatDocument = { MergedChatDocument() } {
        didSet { refresh() }
    }

    /// MATRIX-206: the archived and snoozed rooms, which never count. Read
    /// inside Observation tracking like `mergedChats`.
    public var inboxHiddenRoomIds: @MainActor () -> Set<String> = { [] } {
        didSet { refresh() }
    }

    /// MATRIX-244: where the iOS app writes the snapshot for the
    /// extension. Unused on macOS.
    private let appIconStore: AppIconBadgeStore?

    /// - Parameters:
    ///   - settingsStore: the defaults store that Settings > Notifications
    ///     writes with `@AppStorage`.
    ///   - appIconStore: the App Group store of the iOS app icon badge.
    public init(settingsStore: UserDefaults = .standard, appIconStore: AppIconBadgeStore? = AppIconBadgeStore.platformDefault) {
        self.settingsStore = settingsStore
        self.appIconStore = appIconStore
    }

    /// The number of chats with unread activity, by the rule in `DockBadge`.
    /// Observable through `unreadChats`, the labels, and `mergedChats`.
    public var unreadChatCount: Int {
        DockBadge.unreadChatCount(
            unreadChats.chats.values,
            labelMutedRoomIds: labels?.document.labelMutedRoomIds ?? [],
            mergedChats: mergedChats(),
            hiddenRoomIds: inboxHiddenRoomIds()
        )
    }

    /// Opens the room list and shows the badge. A second call (Restart sync
    /// builds a new room list service) restarts the room list on the new
    /// service.
    ///
    /// - Parameters:
    ///   - roomListService: the room list service `startSync()` just built.
    ///   - labels: the account's labels, for the MATRIX-77 label mute.
    public func start(roomListService: RoomListService, labels: LabelsModel?) async {
        let stopCountAtStart = stopCount
        self.labels = labels
        unreadChats.stop()
        await unreadChats.start(roomListService: roomListService)
        guard stopCount == stopCountAtStart else {
            unreadChats.stop()
            return
        }
        if !isRunning {
            isRunning = true
            defaultsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: settingsStore,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                }
            }
        }
        refresh()
    }

    /// MATRIX-244: writes the badge and the extension's snapshot again, even
    /// when they did not change. On iOS a push badge from the extension or
    /// from the server (a read receipt) can change the icon badge while the
    /// count here stays the same. Does nothing while the controller is
    /// stopped.
    public func reapply() {
        guard isRunning else { return }
        appliedLabel = nil
        appliedSnapshot = nil
        refresh()
    }

    /// Closes the room list and removes the badge.
    public func stop() {
        stopCount += 1
        unreadChats.stop()
        labels = nil
        guard isRunning else { return }
        isRunning = false
        trackingGeneration += 1
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
        defaultsObserver = nil
        apply(nil, snapshot: nil)
    }

    private func refresh() {
        guard isRunning else { return }
        trackingGeneration += 1
        let generation = trackingGeneration
        let (label, snapshot) = withObservationTracking {
            badgeState()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.trackingGeneration else { return }
                self.refresh()
            }
        }
        apply(label, snapshot: snapshot)
    }

    /// The badge label, and on iOS the extension's snapshot, by the rule in
    /// `DockBadge`. The snapshot is nil when the badge is off.
    private func badgeState() -> (label: String?, snapshot: AppIconBadgeSnapshot?) {
        let isEnabled = NotificationPreferences(defaults: settingsStore).showsDockBadge
        #if os(iOS)
            guard isEnabled else { return (nil, nil) }
            let snapshot = AppIconBadgeSnapshot(
                chats: unreadChats.chats.values,
                labelMutedRoomIds: labels?.document.labelMutedRoomIds ?? [],
                mergedChats: mergedChats(),
                hiddenRoomIds: inboxHiddenRoomIds()
            )
            return (DockBadge.label(unreadChatCount: snapshot.count, isEnabled: true), snapshot)
        #else
            return (DockBadge.label(unreadChatCount: unreadChatCount, isEnabled: isEnabled), nil)
        #endif
    }

    /// Writes `label` to the Dock tile or the app icon if it differs from the
    /// last write, and on iOS `snapshot` to the App Group if it differs.
    private func apply(_ label: String?, snapshot: AppIconBadgeSnapshot?) {
        #if os(iOS)
            if appliedSnapshot != .some(snapshot) {
                appliedSnapshot = .some(snapshot)
                appIconStore?.save(snapshot)
            }
        #endif
        if case let .some(applied) = appliedLabel, applied == label {
            return
        }
        appliedLabel = .some(label)
        #if os(macOS)
            NSApp.dockTile.badgeLabel = label
        #elseif os(iOS)
            let count = label.flatMap(Int.init) ?? 0
            UNUserNotificationCenter.current().setBadgeCount(count) { error in
                if let error {
                    Logger.notification.error("app icon badge not set: \(String(describing: error), privacy: .public)")
                }
            }
        #endif
    }
}
