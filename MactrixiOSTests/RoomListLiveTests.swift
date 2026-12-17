@testable import Core
@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-305: the app's own list and chat screens over a fake SDK. These
/// tests fail when a screen does not use the part that the other tests check.
@MainActor
final class RoomListLiveTests: XCTestCase {
    private let log = FakeSDKLog()

    /// The favourite is on the third page. The last row is not on the screen:
    /// it would load a page too.
    func testTheListLoadsThePagesOfItsFavourites() async throws {
        let client = try await FakeSDKClient.makeClient([], log: log)
        let first = (0 ..< 40).map { "!\($0)" }
        client.rooms = first.map { SidebarRoom(room: FakeSDKRoom($0, log)) }
        client.dockBadge.unreadChats.chats = [
            "!0": UnreadChatState(roomId: "!0"),
            "!fav": UnreadChatState(roomId: "!fav", isFavourite: true),
        ]
        var next = ["!b", "!fav", "!c", "!d"].map { SidebarRoom(room: FakeSDKRoom($0, log)) }
        let pages = FakeSDKRoomPages(noHandle: .init())
        pages.addPage = { [weak client] in client?.rooms.append(next.removeFirst()) }
        let entries = FakeSDKRoomEntries(noHandle: .init())
        entries.pages = pages
        client.roomListSubscription = RoomListSubscription(entries)

        show(
            SignedInRoomNavigation(matrixClient: client, sentURL: .constant(nil), notificationOpen: .constant(.init()), banner: nil) {},
            client
        )

        try await until { client.rooms.contains { $0.id == "!fav" } }
        // Longer than the wait before a page.
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(client.rooms.map(\.id), first + ["!b", "!fav"])
    }

    func testARoomThatOpensLosesItsUnreadFlag() async throws {
        let room = FakeSDKRoom("!a", log, isMarkedUnread: true)
        let client = try await FakeSDKClient.makeClient([room], log: log)
        let timeline = LiveTimeline(room: LiveRoom(matrixRoom: room))

        show(LiveTimelineContainer(timeline: timeline, imageLoader: nil) { _ in }, client)

        try await until { log.calls == ["flag !a false"] }
        // Sync brings the flag that another device set before the open.
        room.isMarkedUnread = true
        try await until { log.calls == ["flag !a false", "flag !a false"] }
    }

    func testAThreadThatOpensLeavesTheRoomsUnreadFlag() async throws {
        let room = FakeSDKRoom("!a", log, isMarkedUnread: true)
        let client = try await FakeSDKClient.makeClient([room], log: log)
        let timeline = LiveTimeline(room: LiveRoom(matrixRoom: room), focusThread: "$root")

        show(LiveTimelineContainer(timeline: timeline, imageLoader: nil) { _ in }, client)

        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(log.calls, [])
    }

    func testAMergedChatThatOpensLosesTheFlagOfEachMember() async throws {
        let rooms = ["!a", "!b"].map { FakeSDKRoom($0, log, isMarkedUnread: true) }
        let merged = MergedChatDocument(merges: [MergedChat(id: "merged", name: "Seth", rooms: ["!a", "!b"])])
        log.accountData = try [MergedChatDocument.eventType: MergedChatStoredDocument(merged).jsonString()]
        let client = try await FakeSDKClient.makeClient(rooms, log: log)
        let model = try MergedChatsModel(client: XCTUnwrap(client.client))
        client.mergedChats = model
        await model.refresh()

        show(NavigationStack { MergedChatScreen(mergeId: "merged", imageLoader: nil) }, client)

        try await until { log.calls == ["flag !a false", "flag !b false"] }
    }

    // MARK: - Helpers

    private func until(_ check: () -> Bool, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !check(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(check(), "\(log.calls)", line: line)
    }

    private func show(_ view: some View, _ client: MatrixClient) {
        let appState = AppState()
        appState.matrixClient = client
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return XCTFail("no scene")
        }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view.environment(appState))
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }
    }
}
