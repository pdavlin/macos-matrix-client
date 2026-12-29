import Foundation
import MatrixRustSDK
import Models
import OSLog
import Utils

/// Starts usage analytics in the app (MATRIX-330), and connects the uploads
/// to the signed-in session.
///
/// The store is `<Application Support>/<bundle ID>/Analytics/analytics.sqlite`:
/// the app's own folder, not a session folder and not the App Group. The
/// sign-in cleanup keeps the folder (`MatrixClient.removeOrphanedStores`).
@MainActor
public enum AnalyticsSetup {
    /// The folder of the store in the app's data folder.
    public static let folderName = "Analytics"

    /// The store file.
    public static var storeURL: URL {
        URL.applicationSupportDirectory
            .appending(component: applicationID)
            .appending(component: folderName)
            .appending(component: "analytics.sqlite")
    }

    /// When the launch started, for `app.launch`. Nil until `start()`, and
    /// after the event.
    private static var launch: Launch?

    private struct Launch {
        var start: ContinuousClock.Instant
        /// The user waited for the process: no prewarm and no background
        /// launch.
        var cold: Bool
        /// The time starts at the first activation (a prewarm, or a launch
        /// in the background for a notification action).
        var waitsForActivation: Bool
    }

    /// Starts the shared recorder, unless the process is an XCTest host: a
    /// test, a snapshot run or a fixture records and uploads nothing.
    ///
    /// - Parameter prewarmed: iOS made the process before the user opened
    ///   the app. The launch time then starts at the first foreground, and
    ///   the launch is not cold.
    public static func start(prewarmed: Bool = false, environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard !SessionRestorePolicy.isTestHost(environment: environment) else {
            Logger.analytics.info("XCTest host: analytics stays off")
            return
        }
        Logger.analytics.info("analytics started")
        launch = Launch(start: .now, cold: !prewarmed, waitsForActivation: prewarmed)
        AnalyticsRecorder.shared.start(AnalyticsRecorder.Configuration(
            fileURL: storeURL,
            context: .current(),
            transport: URLSessionAnalyticsTransport()
        ))
    }

    /// The app was active once in this process.
    private static var hasBeenActive = false

    /// iOS launched the app in the background (a notification action with
    /// no scene in the foreground): the launch time starts at the first
    /// foreground, and it is not cold. After the first activation it does
    /// nothing.
    public static func launchStartsAtActivation() {
        guard !hasBeenActive else { return }
        launch?.cold = false
        launch?.waitsForActivation = true
    }

    /// The app became active: `app.foreground`, and the room visits go on
    /// (iOS: a new `room.open` for each segment that the background closed).
    /// A launch that waited starts its time here.
    public static func appDidBecomeActive() {
        hasBeenActive = true
        if launch?.waitsForActivation == true {
            launch?.start = .now
            launch?.waitsForActivation = false
        }
        AnalyticsRecorder.shared.appDidBecomeActive()
        AnalyticsVisitRegistry.shared.appDidBecomeActive()
    }

    /// The app went to the background (on the Mac: it stopped being the
    /// active app): the room visits pause (iOS: `room.close` for each),
    /// `app.background`, and a write. The caller starts the upload.
    public static func appDidEnterBackground() {
        AnalyticsVisitRegistry.shared.appDidEnterBackground()
        AnalyticsRecorder.shared.appDidEnterBackground()
    }

    /// The chat list has its first rows: `app.launch`, once a process. Not
    /// in the background: the launch time starts at the foreground.
    static func chatListDidShowRows() {
        guard let current = launch, !current.waitsForActivation else { return }
        launch = nil
        AnalyticsRecorder.shared.record(.appLaunch(cold: current.cold, msToChatList: (ContinuousClock.now - current.start).milliseconds))
    }
}

public extension AnalyticsRecorder {
    /// Records an event. A shorter name for the call sites.
    static func note(_ event: AnalyticsEvent) {
        shared.record(event)
    }

    /// Records an `app.error`, at most one for each area and code in a
    /// minute: an offline launch fails every image, and a new device can
    /// fail to decrypt hundreds of events at once.
    static func noteError(area: AnalyticsEvent.ErrorArea, code: AnalyticsErrorCode) {
        guard AnalyticsErrorThrottle.shared.allows(area: area, code: code) else { return }
        shared.record(.error(area: area, code: code))
    }
}

extension MatrixClient {
    /// Connects the uploads to this session, once: the upload at launch
    /// follows. The token comes from `Client.requestOpenidToken()`. Nothing
    /// connects for a session that ended during the sync start.
    func connectAnalytics() {
        guard analyticsConnectionID == nil, !sessionHasEnded, !restoreIsUnused, let client else { return }
        let homeserver = client.homeserver()
        guard let userID = try? client.userId(), let deviceID = try? client.deviceId() else { return }
        let connection = AnalyticsConnection(homeserver: homeserver, userID: userID, deviceID: deviceID) { [weak self] in
            guard let client = try await self?.liveClient() else { throw SessionEnded() }
            let token = try await client.requestOpenidToken()
            return AnalyticsToken(accessToken: token.accessToken, expiresInSeconds: token.expiresInSeconds)
        }
        analyticsConnectionID = connection.id
        AnalyticsRecorder.shared.connect(connection)
    }

    /// The sign-out: no upload uses this session again. It ends only this
    /// session's connection, never a newer one.
    func disconnectAnalytics() {
        guard let id = analyticsConnectionID else { return }
        analyticsConnectionID = nil
        AnalyticsRecorder.shared.disconnect(id)
    }
}

extension AnalyticsEvent.SyncState {
    init(_ state: MatrixRustSDK.SyncServiceState) {
        switch state {
        case .idle: self = .idle
        case .running: self = .running
        case .terminated: self = .terminated
        case .error: self = .error
        case .offline: self = .offline
        }
    }
}

extension MatrixClient {
    /// `read.mark` for each room, when the user asked from `source`.
    func noteReadMark(_ action: AnalyticsEvent.ReadAction, roomIds: [String], source: AnalyticsEvent.ReadSource?) {
        guard let source else { return }
        for roomId in roomIds {
            AnalyticsRecorder.note(.readMark(roomID: AnalyticsID(roomId), action: action, source: source))
        }
    }
}

public extension AnalyticsEvent.RoomOpenSource {
    /// The source of a chat that the Mac opened with `WindowState.open`.
    init(_ source: ChatOpenSource) {
        switch source {
        case .click, .listKeyboard, .returnKey: self = .sidebar
        case .quickSwitcher: self = .quickSwitcher
        case .newChat: self = .newChat
        case .notification: self = .notification
        case .shortcut: self = .shortcut
        case .link: self = .deepLink
        case .inboxFlow: self = .inboxFlow
        case .unknown: self = .other
        }
    }
}

/// MATRIX-330: how the user asked for a chat, from the place that asked to
/// the screen that opens it (iOS: a notification tap, a Matrix link). A
/// hint is good for 30 seconds and is taken once.
@MainActor
public enum RoomOpenSourceHints {
    private static var hints: [String: (source: AnalyticsEvent.RoomOpenSource, at: ContinuousClock.Instant)] = [:]

    public static func set(_ source: AnalyticsEvent.RoomOpenSource, for chatID: String) {
        hints[chatID] = (source, .now)
    }

    public static func take(for chatID: String) -> AnalyticsEvent.RoomOpenSource? {
        guard let hint = hints.removeValue(forKey: chatID), ContinuousClock.now - hint.at < .seconds(30) else { return nil }
        return hint.source
    }
}

public extension MergedLiveTimeline {
    /// MATRIX-330: a visit of each member room, while the merged chat shows.
    func startVisits() {
        for member in members {
            member.timeline.startVisit(source: .merged)
        }
    }

    func endVisits() {
        for member in members {
            member.timeline.endVisit()
        }
    }
}

extension SelectedScreen {
    /// The room timeline of the screen, or nil.
    var joinedTimeline: LiveTimeline? {
        if case let .joinedRoom(timeline) = self {
            timeline
        } else {
            nil
        }
    }
}

public extension AnalyticsRecorder {
    /// Runs a media load, and records a failure as an `app.error` of the
    /// area `media` (throttled, `noteError`). A cancel (a row that scrolled
    /// away) is no failure. It runs on the caller's actor: no hop.
    static func reportingMediaFailure<T>(
        isolation _: isolated (any Actor)? = #isolation,
        _ load: () async throws -> T
    ) async throws -> T {
        do {
            return try await load()
        } catch {
            if !AnalyticsUploader.isCancel(error) {
                noteError(area: .media, code: AnalyticsErrorCode(error: error))
            }
            throw error
        }
    }
}
