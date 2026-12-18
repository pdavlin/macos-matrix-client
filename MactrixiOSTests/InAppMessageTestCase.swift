@testable import MactrixiOS
import Models
import Observation
import SwiftUI
import UIKit
import XCTest

/// Hosts the navigation shell in a window with a fixture conversation as the
/// chat, as `ThreadNavigationTests` does, for the in-app banner's tests
/// (MATRIX-298).
@MainActor
class InAppMessageTestCase: XCTestCase {
    @MainActor @Observable
    final class ShellState {
        var thread: ThreadScreenRequest?
        var openRequest: RoomOpenRequest?
        var showsSettings = false
        var viewerItem: MediaViewerItem?
        var showsSheet = false
        var showsAlert = false
        var query: String?
        var showsDrawer = false
        var rooms = SampleRoomListItem.all
    }

    private(set) var window: UIWindow?

    override func setUp() {
        super.setUp()
        executionTimeAllowance = 60
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    func hostAChat() throws -> (ShellState, InAppMessageScene) {
        let (state, scene) = (ShellState(), InAppMessageScene())
        try host(usesStack: true, state: state, scene: scene)
        state.openRequest = RoomOpenRequest(roomID: "!dm1")
        wait(for: .chat(.room("!dm1")), in: scene)
        return (state, scene)
    }

    static func message(roomID: String = "!other") -> InAppMessage {
        InAppMessage(
            target: NotificationTarget(roomId: roomID, eventId: "$e"),
            chat: ChatListRowModel(id: "!other", title: "A chat with a long name"),
            sender: "Ada Lovelace",
            text: "The new icons are in the shared folder. Can you look at the dark ones?"
        )
    }

    /// The shell with the covers that the app's screens have.
    private struct Shell: View {
        @Bindable var state: ShellState
        let scene: InAppMessageScene
        let usesStack: Bool

        var body: some View {
            RoomNavigationShell(
                rooms: state.rooms,
                isLoading: false,
                imageLoader: nil,
                usesStack: usesStack,
                search: RoomListSearch(
                    results: { query in
                        Task { @MainActor in state.query = query }
                        return query.isEmpty ? nil : []
                    },
                    setActive: { _ in }
                ),
                openRequest: state.openRequest,
                rail: RoomListRail(spaces: [], labels: [], labelBadges: [:], selection: .constant(.inbox), name: nil),
                drawer: ChatListRailDrawer(isOpen: state.showsDrawer)
            ) { room in
                RoomDetail(state: state, roomID: room.id)
            }
            .sheet(isPresented: $state.showsSettings) {
                NavigationStack { Text("Settings").inAppMessages(on: .settings) }
            }
            .environment(\.inAppMessageScene, scene)
        }
    }

    private struct RoomDetail: View {
        @Bindable var state: ShellState
        let roomID: String

        @State private var feed = TimelineFixtureFeed()

        private var isFirst: Bool {
            roomID == "!dm1"
        }

        var body: some View {
            TimelineFixtureConversation(feed: feed)
                .sheet(isPresented: isFirst ? $state.showsSheet : .constant(false)) { Text("Sheet") }
                .alert("Alert", isPresented: isFirst ? $state.showsAlert : .constant(false)) {}
                .fullScreenCover(item: isFirst ? $state.viewerItem : .constant(nil)) { MediaViewerScreen(item: $0) }
                .threadDestination(isFirst ? $state.thread : .constant(nil)) { request in
                    Text("Thread").inAppMessages(on: .thread(roomId: roomID, rootEventId: request.rootEventId))
                }
        }
    }

    /// The navigation controller that shows a screen over its root.
    static func pushedStack(in controller: UIViewController?) -> UINavigationController? {
        guard let controller else { return nil }
        if let stack = controller as? UINavigationController, stack.viewControllers.count > 1 { return stack }
        return controller.children.lazy.compactMap { pushedStack(in: $0) }.first
    }

    static func splitView(in controller: UIViewController?) -> UISplitViewController? {
        guard let controller else { return nil }
        return controller as? UISplitViewController ?? controller.children.lazy.compactMap { splitView(in: $0) }.first
    }

    static func searchController(in controller: UIViewController?) -> UISearchController? {
        guard let controller else { return nil }
        return controller.navigationItem.searchController
            ?? controller.children.lazy.compactMap { searchController(in: $0) }.first
    }

    func host(usesStack: Bool, isNarrow: Bool = false, state: ShellState, scene: InAppMessageScene) throws {
        let controller = UIHostingController(rootView: Shell(state: state, scene: scene, usesStack: usesStack))
        if !usesStack {
            controller.traitOverrides.horizontalSizeClass = isNarrow ? .compact : .regular
        }
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: windowScene)
        let size = usesStack || isNarrow ? CGSize(width: 390, height: 844) : CGSize(width: 1024, height: 768)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
        scene.phase = .active
        spin(0.2)
    }

    func wait(for screen: ForegroundScreen, in scene: InAppMessageScene, line: UInt = #line) {
        XCTAssertTrue(waitUntil { scene.screen == screen }, "the screen is \(scene.screen)", line: line)
        // A screen that leaves reports when its animation ends.
        let isInFront = waitUntil { scene.places.first == .screen(screen) && scene.isInFront }
        XCTAssertTrue(isInFront, "no place in front at \(scene.places)", line: line)
        spin(0.8)
        XCTAssertEqual(scene.places.first, .screen(screen), line: line)
        XCTAssertTrue(scene.isInFront, line: line)
    }

    func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date.now.addingTimeInterval(seconds))
    }

    func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.05))
        }
        return condition()
    }
}
