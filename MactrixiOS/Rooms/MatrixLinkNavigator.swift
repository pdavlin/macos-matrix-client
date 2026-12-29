import Core
import Models
import OSLog
import SwiftUI
import UIKit

/// Opens Matrix links in the iOS navigation (MATRIX-257), as the Mac
/// `BodyLinkRouter` does (MATRIX-203).
///
/// A tap on a link of a message body goes to `openURLAction`. The SDK parses
/// the link (`MatrixLink(url:)`, `parseMatrixEntityFrom(uri:)`), and the
/// shared router rule (`BodyLinkRoute.route`) sends a Matrix link here; any
/// other link opens outside the app, as before. A `matrix:` URI that the
/// system sends the app comes here too (`openSentURL(_:)`).
///
/// The SDK answers the questions about the account
/// (`MatrixClient.matrixLinkFacts(_:)`), and `MatrixLinkPhoneRoute` decides:
/// a joined room opens in the shell (`roomRequest`), with its event
/// (`pendingFocus`, which the room screen takes); any other link opens
/// outside the app (`MatrixLink.outsideURL(tapped:)`).
@MainActor @Observable
final class MatrixLinkNavigator {
    /// The room the shell opens next, or nil.
    private(set) var roomRequest: RoomOpenRequest?
    /// The event the room screen of `roomId` shows when it opens, or nil.
    private(set) var pendingFocus: MatrixLinkEventFocus?

    @ObservationIgnored private let facts: @MainActor (MatrixLink) async -> MatrixLinkFacts
    @ObservationIgnored private let openOutside: @MainActor (URL) -> Void

    /// - Parameters:
    ///   - facts: the SDK's answers about a link.
    ///   - openOutside: opens a link outside the app.
    init(
        facts: @escaping @MainActor (MatrixLink) async -> MatrixLinkFacts,
        openOutside: @escaping @MainActor (URL) -> Void = { UIApplication.shared.open($0) }
    ) {
        self.facts = facts
        self.openOutside = openOutside
    }

    convenience init(client: MatrixClient) {
        self.init(facts: { [weak client] link in
            await client?.matrixLinkFacts(link) ?? MatrixLinkFacts()
        })
    }

    /// The `openURL` action for message bodies: a Matrix link opens in the
    /// app, any other link opens outside it.
    var openURLAction: OpenURLAction {
        OpenURLAction { [weak self] url in
            guard let self, case let .matrix(link) = Self.route(url) else { return .systemAction(url) }
            Task { await self.open(link, url: url) }
            return .handled
        }
    }

    /// A URL the system sent the app: a `matrix:` URI from another app.
    func openSentURL(_ url: URL) {
        guard let link = MatrixLink(url: url) else {
            Logger.roomList.info("matrix link: the sent URL is not a Matrix link")
            return
        }
        Task { await open(link, url: url) }
    }

    /// Opens `link`: the room in the shell, or the link outside the app.
    ///
    /// - Parameter url: the link as tapped or sent.
    func open(_ link: MatrixLink, url: URL) async {
        let facts = await facts(link)
        let route = MatrixLinkPhoneRoute.make(link: link, facts: facts)
        Logger.roomList.info("matrix link: \(String(describing: route), privacy: .private)")
        switch route {
        case let .open(roomId, focus):
            pendingFocus = focus
            RoomOpenSourceHints.set(.deepLink, for: roomId)
            roomRequest = RoomOpenRequest(roomID: roomId)
        case .outside:
            guard let outsideURL = link.outsideURL(tapped: url) else {
                Logger.roomList.info("matrix link: no link outside the app for this room ID")
                return
            }
            openOutside(outsideURL)
        }
    }

    /// MATRIX-287: opens the chat of a notification tap, the way a link
    /// opens a room: pushed on iPhone, selected on iPad. With a focus, the
    /// room screen or the merged chat screen opens the thread.
    ///
    /// - Parameters:
    ///   - chat: the room, or the merged chat that holds it
    ///     (`NotificationOpenRoute`).
    ///   - focus: the thread message to show, or nil for the chat only.
    func open(_ chat: ChatSelection, focus: MatrixLinkEventFocus?) {
        pendingFocus = focus
        // MATRIX-330: the room screen takes it.
        RoomOpenSourceHints.set(.notification, for: chat.itemId)
        roomRequest = RoomOpenRequest(roomID: chat.itemId)
    }

    /// MATRIX-298: shows the room list, for a tap on a message of a room
    /// that the account does not know yet.
    func openRoomList() {
        pendingFocus = nil
        roomRequest = RoomOpenRequest(roomID: nil)
    }

    /// Takes the pending event when its room is `roomId`. The request is
    /// then gone.
    func takeFocus(inRoom roomId: String) -> MatrixLinkEventFocus? {
        guard let focus = pendingFocus, focus.roomId == roomId else { return nil }
        pendingFocus = nil
        return focus
    }

    /// The shared router rule. A phone has no modifier keys and no post
    /// peek.
    private static func route(_ url: URL) -> BodyLinkRoute {
        BodyLinkRoute.route(isPlainClick: true, matrixLink: MatrixLink(url: url), isPostPeekLink: false)
    }
}

/// A request to the navigation shell to open a room (MATRIX-257). Each
/// request is new, so a second link to the same room opens it again.
struct RoomOpenRequest: Equatable {
    let id = UUID()
    /// Nil: the shell closes the open room and shows the list (MATRIX-298).
    let roomID: String?
}

/// How the shell opens a room for a Matrix link (MATRIX-257).
enum RoomLinkOpening {
    /// The iPhone stack path: a room already on the stack comes to the top,
    /// with the rooms above it popped; any other room is pushed, so Back
    /// returns to the room with the link.
    static func path(_ path: [String], opening roomID: String) -> [String] {
        if let index = path.firstIndex(of: roomID) {
            return Array(path[...index])
        }
        return path + [roomID]
    }
}

/// What a room screen does with the event of a Matrix link (MATRIX-257), as
/// the Mac `WindowState` does: the room timeline scrolls to the event, or to
/// its thread root, and a thread reply opens the thread screen on its root,
/// scrolled to the reply. Any other event closes an open thread screen.
struct LinkEventFocusSteps: Equatable {
    /// The event the room timeline scrolls to.
    let roomEventId: String
    /// The thread screen to show, or nil for none.
    let thread: ThreadScreenRequest?

    init(_ focus: MatrixLinkEventFocus) {
        if let root = focus.threadRootId {
            roomEventId = root
            thread = .link(rootEventId: root, eventId: focus.eventId)
        } else {
            roomEventId = focus.eventId
            thread = nil
        }
    }
}

extension EnvironmentValues {
    /// The Matrix link navigator of the signed-in shell (MATRIX-257). Nil
    /// outside it (previews, fixtures).
    @Entry var matrixLinkNavigator: MatrixLinkNavigator?
}

extension View {
    /// Sets the `openURL` of a timeline row to the container's action
    /// (MATRIX-257). A cell does not inherit the container's environment,
    /// so the row sets it again. Nil keeps the system's action, which opens
    /// the link outside the app.
    func rowOpenURL(_ openURL: OpenURLAction?) -> some View {
        transformEnvironment(\.openURL) { action in
            if let openURL { action = openURL }
        }
    }
}
