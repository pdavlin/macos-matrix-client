import Foundation
import Observation

/// What one place of the in-app banner knows about its screen (MATRIX-298).
@MainActor
public protocol InAppMessageHost: AnyObject {
    /// Whether the place is in the window: not under another chat, and not
    /// in a hidden sidebar.
    var isOnScreen: Bool { get }
    /// Whether a sheet, a picker, an alert, or a menu is over the place.
    var isCovered: Bool { get }
    /// How long the user sees the banner.
    var duration: Duration { get }
    /// Makes the haptic and the VoiceOver announcement.
    func alert(_ message: InAppMessage)
}

/// What one scene of the iOS app shows, and its in-app banner (MATRIX-298).
/// On an iPad each scene has its own.
///
/// The navigation shell reports the open chat from its path or selection.
/// The screens that cover it (a thread, Settings, the media viewer) report
/// when they appear and disappear. The order of those reports does not
/// count: when a chat opens over a thread, SwiftUI reports the chat under
/// the thread last. So each kind of screen has its own value, and the
/// highest one is on top.
///
/// The system shows nothing for a message that the app took over, so a
/// message never goes away unseen. It waits while no place can show it: a
/// sheet is over the screen, or the screen changes. The banner, the haptic,
/// the announcement, and the banner's time start when a place is in front.
/// The wait ends without a banner when the message's chat comes on screen.
/// Only the newest message waits.
@MainActor @Observable
public final class InAppMessageScene {
    public enum Phase: Equatable, Sendable {
        case active
        case inactive
        case background
    }

    private struct Entry {
        let message: InAppMessage
        let document: MergedChatDocument
        let alerts: Bool
    }

    private struct PlacedHost {
        let place: InAppMessagePlace
        weak var host: (any InAppMessageHost)?
    }

    /// How often the scene looks at its places while it has a message.
    /// UIKit does not report when a sheet opens or closes.
    static let step = Duration.milliseconds(200)
    /// The most time that one step counts. A step takes longer when the main
    /// thread is busy; the user does not see a banner that is not drawn.
    static let longestStep = Duration.seconds(1)
    /// A banner that the user saw for less time waits for the next screen
    /// when its own goes away.
    static let seenTime = Duration.seconds(1)

    /// The banner on screen, or nil.
    public private(set) var message: InAppMessage?
    /// The place that draws `message`.
    public private(set) var place: InAppMessagePlace?
    /// The tap on a banner or a system notification that waits for its chat
    /// to open. It stays in the scene that the user tapped (`takeTap`).
    public var opened = NotificationOpenInbox()
    /// The scene's phase, as SwiftUI reports it.
    @ObservationIgnored public var phase = Phase.inactive {
        didSet {
            if phase == .background {
                // The user saw the banner, so it does not come back later.
                if message != nil { clear() }
                if opened.roomWaitID != nil { opened.drop() }
            }
            advance(by: .zero)
        }
    }

    /// Whether a finger or the VoiceOver focus is on the banner. Its time
    /// then stops.
    @ObservationIgnored public var isHeld = false

    @ObservationIgnored private var entry: Entry?
    /// How long the user saw the banner.
    @ObservationIgnored private var seen = Duration.zero
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var hosts: [PlacedHost] = []

    @ObservationIgnored private var chat: ChatSelection?
    @ObservationIgnored private var thread: ForegroundScreen?
    @ObservationIgnored private var showsSettings = false
    @ObservationIgnored private var showsMediaViewer = false
    @ObservationIgnored private var showsDrawer = false
    @ObservationIgnored private var rowIds: Set<String> = []
    @ObservationIgnored private var showsSearchResults = false
    @ObservationIgnored private var showsSearch = false

    public init() {}

    // MARK: The screen

    /// The screen that the user sees, for the rule.
    public var screen: ForegroundScreen {
        if showsSettings { return .settings }
        guard let chat else { return .chatList }
        return thread ?? .chat(chat)
    }

    /// The places that can draw the banner now, best first.
    public var places: [InAppMessagePlace] {
        if showsMediaViewer { return [.mediaViewer] }
        guard screen == .chatList else { return [.screen(screen)] }
        return showsDrawer ? [.drawer] : [.screen(.chatList), .emptyDetail]
    }

    /// The navigation shell opened a chat, or closed it (nil).
    public func showChat(_ chat: ChatSelection?) {
        update { self.chat = chat }
    }

    /// The rows that the chat list has now.
    ///
    /// - Parameters:
    ///   - rowIds: the IDs of the list's chats: rooms and merged chats.
    ///   - showsSearchResults: search results are in place of the rows.
    public func showList(rowIds: Set<String>, showsSearchResults: Bool) {
        self.rowIds = rowIds
        self.showsSearchResults = showsSearchResults
    }

    /// A screen that covers the chat or the list appeared. A chat does not
    /// count here: `showChat(_:)` reports it.
    public func appeared(_ place: InAppMessagePlace) {
        update {
            switch place {
            case .mediaViewer: showsMediaViewer = true
            case .drawer: showsDrawer = true
            case .emptyDetail: break
            case .screen(.settings): showsSettings = true
            case let .screen(screen): if case .thread = screen { thread = screen }
            }
        }
    }

    /// A screen that covers the chat or the list disappeared.
    public func disappeared(_ place: InAppMessagePlace) {
        update {
            switch place {
            case .mediaViewer: showsMediaViewer = false
            case .drawer: showsDrawer = false
            case .emptyDetail: break
            case .screen(.settings): showsSettings = false
            // The thread of another chat may be here already.
            case let .screen(screen): if thread == screen { thread = nil }
            }
        }
    }

    /// The search field of the chat list opened or closed.
    public func showSearch(_ isOpen: Bool) {
        update { showsSearch = isOpen }
    }

    /// Whether the user sees the chat list and works with nothing over it.
    private var isListOnScreen: Bool {
        places.first == .screen(.chatList) && !showsSearch
    }

    /// Decides the tap that waits in this scene (`NotificationOpenInbox`).
    public func takeTap(_ decide: (NotificationTarget) -> NotificationOpenRoute) -> NotificationOpenRoute? {
        opened.take(isListOnScreen: isListOnScreen, decide)
    }

    private func update(_ change: () -> Void) {
        let old = screen
        change()
        if let entry, screen != old, shows(entry.message.target, document: entry.document) { clear() }
        if let place, !places.contains(place) { leavePlace() }
        if opened.goesToList, isListOnScreen { opened.reachedList() }
        advance(by: .zero)
    }

    /// Whether the user sees the message of `target` without a banner: in
    /// its chat or its thread, or as a row of the list.
    public func shows(_ target: NotificationTarget, document: MergedChatDocument) -> Bool {
        guard screen == .chatList else {
            return NotificationPresentation.isOnScreen(target, screen, document: document)
        }
        // The rows are behind the drawer, or in a hidden sidebar.
        guard !showsDrawer, hosts(at: .screen(.chatList)).contains(where: \.isOnScreen) else { return false }
        return NotificationPresentation.listShows(
            roomId: target.roomId,
            rowIds: rowIds,
            showsSearchResults: showsSearchResults,
            document: document
        )
    }

    // MARK: The places

    /// Adds a place. A message that waits shows at the clock's next step and
    /// not here: SwiftUI makes the host while it updates its views.
    public func add(_ host: any InAppMessageHost, at place: InAppMessagePlace) {
        remove(host)
        hosts.append(PlacedHost(place: place, host: host))
    }

    public func remove(_ host: any InAppMessageHost) {
        hosts.removeAll { $0.host == nil || $0.host === host }
    }

    private func hosts(at place: InAppMessagePlace) -> [any InAppMessageHost] {
        hosts.filter { $0.place == place }.compactMap(\.host)
    }

    /// The place that the user sees, with nothing over it, or nil.
    private var front: (place: InAppMessagePlace, host: any InAppMessageHost)? {
        guard phase == .active else { return nil }
        for place in places {
            if let host = hosts(at: place).first(where: { $0.isOnScreen && !$0.isCovered }) {
                return (place, host)
            }
        }
        return nil
    }

    /// Whether a banner would show at once.
    public var isInFront: Bool {
        front != nil
    }

    // MARK: The banner

    /// Whether a message waits for a place in front.
    public var isWaiting: Bool {
        entry != nil && message == nil
    }

    /// The banner that `place` draws, or nil.
    public func message(at place: InAppMessagePlace) -> InAppMessage? {
        self.place == place ? message : nil
    }

    /// Shows `message` in place of an older one, when a place is in front.
    ///
    /// - Parameters:
    ///   - document: the account's merged chats.
    ///   - alerts: whether this scene makes the haptic and the VoiceOver
    ///     announcement. With two scenes, one of them does.
    public func show(_ message: InAppMessage, document: MergedChatDocument = MergedChatDocument(), alerts: Bool = true) {
        clear()
        entry = Entry(message: message, document: document, alerts: alerts)
        advance(by: .zero)
        startClock()
    }

    /// Takes the banner of message `id` away. A newer banner stays.
    public func dismiss(_ id: InAppMessage.ID) {
        guard entry?.message.id == id else { return }
        clear()
    }

    /// A tap on the banner of `message`: its chat opens in this scene.
    public func open(_ message: InAppMessage) {
        dismiss(message.id)
        opened.receive(message.target)
    }

    private func clear() {
        entry = nil
        hideBanner()
    }

    private func hideBanner() {
        // A write of the same value also draws the places again.
        if message != nil { message = nil }
        if place != nil { place = nil }
        isHeld = false
        seen = .zero
    }

    /// The banner's place went away. The message waits for the next one if
    /// the user hardly saw it.
    private func leavePlace() {
        if seen >= Self.seenTime {
            clear()
        } else {
            hideBanner()
        }
    }

    /// Shows the waiting message when a place is in front, and counts the
    /// time that the user sees the banner.
    func advance(by elapsed: Duration) {
        guard let entry else { return }
        let front = front
        if let place, place != front?.place {
            // Something covers the banner: its time stops. Another place in
            // front takes it over.
            guard front != nil else { return }
            leavePlace()
            advance(by: .zero)
            return
        }
        guard let front else { return }
        guard message != nil else {
            if shows(entry.message.target, document: entry.document) {
                clear()
            } else {
                message = entry.message
                place = front.place
                if entry.alerts { front.host.alert(entry.message) }
            }
            return
        }
        if isHeld {
            // After a hold, the banner has most of its time again.
            seen = min(seen, Self.seenTime)
            return
        }
        seen += elapsed
        if seen >= front.host.duration { clear() }
    }

    /// Runs while the scene has a message.
    private func startClock() {
        guard clock == nil else { return }
        clock = Task { [weak self] in
            var last = ContinuousClock.now
            while true {
                do {
                    try await Task.sleep(for: Self.step)
                } catch {
                    return
                }
                let now = ContinuousClock.now
                guard let self, tick(now - last) else { return }
                last = now
            }
        }
    }

    /// - Returns: whether the clock goes on.
    private func tick(_ elapsed: Duration) -> Bool {
        advance(by: min(elapsed, Self.longestStep))
        if entry == nil { clock = nil }
        return entry != nil
    }
}

/// The scenes of the iOS app that can show an in-app banner (MATRIX-298).
/// A scene is here while its signed-in shell is.
@MainActor
public final class InAppMessageCenter {
    private struct WeakScene {
        weak var scene: InAppMessageScene?
    }

    private var weakScenes: [WeakScene] = []

    public init() {}

    private var scenes: [InAppMessageScene] {
        weakScenes.compactMap(\.scene)
    }

    public func add(_ scene: InAppMessageScene) {
        remove(scene)
        weakScenes.append(WeakScene(scene: scene))
    }

    public func remove(_ scene: InAppMessageScene) {
        weakScenes.removeAll { $0.scene == nil || $0.scene === scene }
    }

    /// What the system does with `push`.
    public func presentation(of push: ForegroundPush, document: MergedChatDocument) -> ForegroundPushPresentation {
        NotificationPresentation.foreground(
            push,
            activeScreens: scenes.filter { $0.phase == .active }.map(\.screen),
            inactiveScreens: scenes.filter { $0.phase == .inactive }.map(\.screen),
            document: document
        )
    }

    /// Shows `message` in each active scene that does not show it already.
    /// A snooze end, a reminder, and a message of a Low Priority or
    /// label-muted chat have no in-app banner.
    public func show(_ message: InAppMessage, for push: ForegroundPush, document: MergedChatDocument) {
        guard let target = push.target, !push.isReminder, !push.isQuiet else { return }
        let showing = scenes.filter { $0.phase == .active && !$0.shows(target, document: document) }
        // A banner that waits must not keep the haptic from one that shows.
        let alerting = showing.first(where: \.isInFront) ?? showing.first
        for scene in showing {
            scene.show(message, document: document, alerts: scene === alerting)
        }
    }
}
