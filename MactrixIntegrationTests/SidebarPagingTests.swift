import AppKit
@_spi(Testing) import Core
@testable import Mactrix
import MatrixRustSDK
import Models
import SwiftUI
import XCTest

/// MATRIX-310: the Mac sidebar over a fake SDK list. The SDK list has 100
/// rooms for each page, and the sidebar must load the next pages. These tests
/// fail when the sidebar does not load a page, or loads one too many.
///
/// They run in the test host (`io.davlin.matrixclient.tests`), with a client
/// that has no server and no account. CI runs them with
/// `-only-testing:MactrixIntegrationTests/SidebarPagingTests`, and
/// `scripts/test.sh` runs them.
@MainActor
final class SidebarPagingTests: XCTestCase {
    /// The favourite is on the second page. The last row is not on the
    /// screen, so only the favourite loads a page.
    func testTheSidebarLoadsThePageOfAFavourite() async throws {
        let list = try await PagedList(chats: 250)
        list.client.dockBadge.unreadChats.replaceChats([
            "!0": UnreadChatState(roomId: "!0"),
            "!150": UnreadChatState(roomId: "!150", isFavourite: true),
        ])

        show(list.client, WindowState())

        try await until { list.client.rooms.contains { $0.id == "!150" } }
        // Longer than the wait before a page.
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(list.client.rooms.count, 200)
        XCTAssertEqual(list.pageRequests, 1, "\(list.requestCounts)")
    }

    /// A long list with each favourite loads no page before a scroll.
    func testALongListLoadsNoPage() async throws {
        let list = try await PagedList(chats: 250)
        list.client.dockBadge.unreadChats.replaceChats(["!0": UnreadChatState(roomId: "!0", isFavourite: true)])

        show(list.client, WindowState())

        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(list.pageRequests, 0)
        XCTAssertEqual(list.client.rooms.count, 100)
    }

    /// The first page shows no chat (each room is a space, which the sidebar
    /// leaves out), so the list loads the next page. That page has 10 chats,
    /// and its last row is on the screen. The list then holds each room, so
    /// it loads no other page, also when sync brings a room.
    func testAListLoadsPagesToItsEnd() async throws {
        let list = try await PagedList(spaces: 140, chats: 10)

        show(list.client, WindowState())

        try await until { list.client.rooms.count == 150 }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(list.pageRequests, 1, "\(list.requestCounts)")

        list.client.rooms.append(SidebarRoom(room: PagedRoom("!new")))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(list.pageRequests, 1, "\(list.requestCounts)")
    }

    /// The SDK keeps its limit of 200 when the filter changes. It sends the
    /// first page of the new filter, 100 spaces and no chat, and the rest up
    /// to the limit after it. The first page asks for no page.
    func testAFilterChangeAsksForNoPage() async throws {
        let list = try await PagedList(spaces: 140, chats: 10)
        let windowState = WindowState()
        show(list.client, windowState)
        try await until { list.client.rooms.count == 150 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(list.pageRequests, 1, "\(list.requestCounts)")

        windowState.chatListFilter = .people

        try await until { list.filterChanges == 1 && list.client.rooms.count == 150 }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(list.pageRequests, 1, "\(list.requestCounts)")
    }

    /// The other window was active last, so the client's list has its
    /// filter. Neither window loads a page: the Inbox window does not show
    /// that list, and Unread has no favourite rule.
    func testAWindowLoadsNoPageOfTheListOfAnotherWindow() async throws {
        let list = try await PagedList(chats: 250)
        list.client.dockBadge.unreadChats.replaceChats(["!150": UnreadChatState(roomId: "!150", isFavourite: true)])
        let other = WindowState()
        other.chatListFilter = .unread

        show(list.client, WindowState())
        show(list.client, other)

        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(list.client.chatListFilter, .unread)
        XCTAssertEqual(list.pageRequests, 0)
    }

    /// Two windows with the same list ask for one page, not two.
    func testTwoWindowsWithTheSameListLoadOnePage() async throws {
        let list = try await PagedList(chats: 250)
        list.client.dockBadge.unreadChats.replaceChats(["!150": UnreadChatState(roomId: "!150", isFavourite: true)])

        show(list.client, WindowState())
        show(list.client, WindowState())

        try await until { list.client.rooms.contains { $0.id == "!150" } }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(list.pageRequests, 1, "\(list.requestCounts)")
        XCTAssertEqual(list.client.rooms.count, 200)
    }

    /// The favourite is on no page, so the list loads pages to its end:
    /// 200 rooms, the server's count. The SDK adds no page at its count, so
    /// the sidebar does not ask for one. Then a room joins: the list stays
    /// full at 200, and its last room goes out of it. The waiting page
    /// loads, and that room shows again.
    func testARoomThatJoinsLaterShows() async throws {
        let list = try await PagedList(chats: 200)
        list.client.dockBadge.unreadChats.replaceChats(["!gone": UnreadChatState(roomId: "!gone", isFavourite: true)])

        show(list.client, WindowState())

        try await until { list.client.rooms.count == 200 }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(list.pageRequests, 1, "\(list.requestCounts)")

        list.join("!new")
        try await until { list.client.rooms.contains { $0.id == "!199" } }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(list.client.rooms.count, 201)
        XCTAssertEqual(list.pageRequests, 2, "\(list.requestCounts)")
    }

    // MARK: - Helpers

    private func until(_ check: () -> Bool, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !check(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(check(), line: line)
    }

    /// Shows the sidebar of a window, 600 pt high: about ten rows.
    private func show(_ client: MatrixClient, _ windowState: WindowState) {
        let appState = AppState()
        appState.matrixClient = client
        let view = SidebarView()
            .environment(appState)
            .environment(windowState)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: view)
        window.setContentSize(NSSize(width: 420, height: 600))
        window.orderFront(nil)
        addTeardownBlock { @MainActor in
            window.orderOut(nil)
            window.contentViewController = nil
        }
    }
}

/// A client with no server, and an SDK list of `spaces` spaces, then
/// `chats` chats, newest first. As the SDK's list, it holds its pages of 100
/// rooms, or each room when they are fewer, and a page's rooms come later
/// through the list's stream. As `add_one_page`, it adds no page when its
/// limit is at its count of the rooms.
@MainActor
private final class PagedList {
    let client: MatrixClient
    private(set) var pageRequests = 0
    private(set) var requestCounts: [Int] = []
    private var all: [PagedRoom]
    private var limit = 100

    init(spaces: Int = 0, chats: Int) async throws {
        all = (0 ..< spaces).map { PagedRoom("!space\($0)", isSpace: true) } + (0 ..< chats).map { PagedRoom("!\($0)") }
        let url = "http://127.0.0.1:1"
        let sdkClient = try await ClientBuilder()
            .homeserverUrl(url: url)
            .slidingSyncVersionBuilder(versionBuilder: .native)
            .build()
        try await sdkClient.restoreSession(session: Session(
            accessToken: "token",
            refreshToken: nil,
            userId: "@dev:example.org",
            deviceId: "DEVICE",
            homeserverUrl: url,
            oauthData: nil,
            slidingSyncVersion: .native
        ))
        client = await MatrixClient(storeID: "SidebarPagingTests-\(UUID())", storePassphrase: "", client: sdkClient)
        client.rooms = all.prefix(limit).map { SidebarRoom(room: $0) }
        client.noteRoomListRan()

        let pages = PagedController(noHandle: .init())
        pages.addPage = { [weak self] in self?.addPage() }
        pages.changeFilter = { [weak self] in self?.changeFilter() }
        let entries = PagedEntries(noHandle: .init())
        entries.pages = pages
        client.useRoomList(entries)
        noteMaximum()
    }

    /// A new room, the newest. The SDK sends the rooms, then its new count.
    func join(_ roomID: String) {
        all.insert(PagedRoom(roomID), at: 0)
        client.rooms = all.prefix(limit).map { SidebarRoom(room: $0) }
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            noteMaximum()
        }
    }

    private func noteMaximum() {
        client.noteRoomListLoadingState(.loaded(maximumNumberOfRooms: UInt32(all.count)))
    }

    private(set) var filterChanges = 0

    /// As the SDK does: the first page now, and the rest up to the limit
    /// later. The fake has no filter, so the rooms stay the same.
    private func changeFilter() {
        filterChanges += 1
        client.rooms = all.prefix(100).map { SidebarRoom(room: $0) }
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            client.rooms.append(contentsOf: all[min(100, all.count) ..< min(limit, all.count)].map { SidebarRoom(room: $0) })
        }
    }

    private func addPage() {
        pageRequests += 1
        requestCounts.append(client.rooms.count)
        guard limit < all.count else { return }
        let start = min(limit, all.count)
        limit += 100
        let page = all[start ..< min(limit, all.count)]
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            client.rooms.append(contentsOf: page.map { SidebarRoom(room: $0) })
        }
    }
}

private final class PagedHandle: TaskHandle, @unchecked Sendable {
    override func cancel() {}
    override func isFinished() -> Bool {
        true
    }
}

private final class PagedEntries: RoomListEntriesWithDynamicAdaptersResult, @unchecked Sendable {
    nonisolated(unsafe) var pages: PagedController!

    override func controller() -> RoomListDynamicEntriesController {
        pages
    }

    override func entriesStream() -> TaskHandle {
        PagedHandle(noHandle: .init())
    }
}

private final class PagedController: RoomListDynamicEntriesController, @unchecked Sendable {
    nonisolated(unsafe) var addPage: @MainActor () -> Void = {}
    nonisolated(unsafe) var changeFilter: @MainActor () -> Void = {}

    override func addOnePage() {
        MainActor.assumeIsolated { addPage() }
    }

    override func setFilter(kind _: RoomListEntriesDynamicFilterKind) -> Bool {
        MainActor.assumeIsolated { changeFilter() }
        return true
    }
}

/// A joined room with no messages. The fake has no Rust object, so it
/// overrides each method that the sidebar calls.
private final class PagedRoom: MatrixRustSDK.Room, @unchecked Sendable {
    nonisolated(unsafe) var roomID = ""
    nonisolated(unsafe) var isSpaceRoom = false

    convenience init(_ roomID: String, isSpace: Bool = false) {
        self.init(noHandle: .init())
        self.roomID = roomID
        isSpaceRoom = isSpace
    }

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
        isSpaceRoom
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

    override func latestEvent() async -> LatestEventValue {
        .none
    }

    override func roomInfo() async throws -> MatrixRustSDK.RoomInfo {
        throw PagedRoomError()
    }

    override func subscribeToRoomInfoUpdates(listener _: RoomInfoListener) -> TaskHandle {
        PagedHandle(noHandle: .init())
    }

    override func subscribeToTypingNotifications(listener _: TypingNotificationsListener) -> TaskHandle {
        PagedHandle(noHandle: .init())
    }

    override func membersNoSync() async throws -> RoomMembersIterator {
        throw PagedRoomError()
    }

    override func members() async throws -> RoomMembersIterator {
        throw PagedRoomError()
    }

    override func loadComposerDraft(threadRoot _: String?) async throws -> ComposerDraft? {
        nil
    }
}

private struct PagedRoomError: Error {}
