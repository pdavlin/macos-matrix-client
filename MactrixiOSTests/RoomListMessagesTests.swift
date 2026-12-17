import Core
@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-299: the note with Undo, a failure, and the sync line are one bar
/// under the chat list. It takes space from the list, so no row stays behind
/// it, and it takes none without a message.
@MainActor
final class RoomListMessagesTests: XCTestCase {
    @MainActor @Observable
    final class SyncState {
        var line = SyncStatusLine.hidden
        var count = 30
    }

    private struct Host: View {
        let state: SyncState
        let runner: RoomListActionRunner

        var body: some View {
            RoomNavigationShell(
                rooms: (0 ..< state.count).map { SampleRoomListItem(id: "!\($0)", title: "Sam \($0)") },
                isLoading: false,
                imageLoader: nil,
                usesStack: true,
                filter: .constant(.inbox),
                sync: RoomListSync(line: state.line) {},
                actionRunner: runner
            ) { _ in
                EmptyView()
            }
        }
    }

    private let state = SyncState()
    /// Its messages stay.
    private let runner = RoomListActionRunner(wait: waitForever)

    private static func waitForever() async {
        try? await Task.sleep(for: .seconds(3600))
    }

    private func archive() async {
        let service = RoomListChatService(perform: { _, name in .archived(name, undoStates: ["!x": InboxRoomState()]) })
        await runner.perform(RoomListActionRequest(action: .inbox(.archive), roomIDs: ["!x"]), chat: "Maya", service: service)
    }

    private func failToMute() async {
        let service = RoomListChatService(perform: { $0.action.failure(chat: $1) })
        await runner.perform(RoomListActionRequest(action: .mute, roomIDs: ["!y"]), chat: "Nora", service: service)
    }

    func testEachMessageTakesItsOwnSpaceFromTheList() async throws {
        let list = try host()
        let empty = list.adjustedContentInset.bottom

        await archive()
        settle()
        let note = list.adjustedContentInset.bottom
        XCTAssertGreaterThanOrEqual(note - empty, 44, "The note")

        state.line = .offline
        settle()
        let noteAndLine = list.adjustedContentInset.bottom
        XCTAssertGreaterThanOrEqual(noteAndLine - note, 44, "The sync line under the note")

        await failToMute()
        settle()
        XCTAssertEqual(list.adjustedContentInset.bottom, noteAndLine, accuracy: 0.5, "A failure has the place of the sync line")
    }

    func testTheBarGoesWithItsMessage() throws {
        let list = try host()
        let empty = list.adjustedContentInset.bottom

        state.line = .offline
        settle()
        state.line = .hidden
        settle()

        XCTAssertEqual(list.adjustedContentInset.bottom, empty, accuracy: 0.5)
    }

    /// At the end of the list, the rows move up with the bar.
    func testTheLastChatStaysOverTheBarWhenAMessageComes() async throws {
        let list = try host()
        scrollToEnd(of: list)
        XCTAssertEqual(try gapUnderTheLastChat(in: list), 0, accuracy: 1)

        state.line = .offline
        settle()
        XCTAssertEqual(try gapUnderTheLastChat(in: list), 0, accuracy: 1, "The sync line")

        await archive()
        settle()
        settle()
        XCTAssertEqual(try gapUnderTheLastChat(in: list), 0, accuracy: 1, "The note over the sync line")
    }

    /// The bars come after the rows at the launch, and the line can be there
    /// from the start: the list stays at its top.
    func testTheListStartsAtItsTop() throws {
        state.line = .offline
        for count in [10, 30] {
            state.count = count
            let list = try host()
            XCTAssertEqual(list.contentOffset.y, -list.adjustedContentInset.top, accuracy: 0.5, "\(count) chats")
        }
    }

    /// At another place, a message does not move the rows.
    func testAMessageDoesNotMoveTheRowsAwayFromTheEnd() async throws {
        let list = try host()
        list.setContentOffset(CGPoint(x: 0, y: 200), animated: false)
        settle()
        let place = list.contentOffset.y

        state.line = .offline
        await archive()
        settle()
        settle()

        XCTAssertEqual(list.contentOffset.y, place, accuracy: 0.5)
    }

    /// The space between the last row and the bar. Negative: the bar covers
    /// the row.
    private func gapUnderTheLastChat(in list: UICollectionView) throws -> CGFloat {
        let last = try XCTUnwrap(list.visibleCells.max { $0.frame.maxY < $1.frame.maxY })
        XCTAssertEqual(list.indexPath(for: last)?.item, list.numberOfItems(inSection: list.numberOfSections - 1) - 1)
        return list.bounds.maxY - list.adjustedContentInset.bottom - last.frame.maxY
    }

    private func scrollToEnd(of list: UICollectionView) {
        for _ in 0 ..< 3 {
            let end = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
            list.setContentOffset(CGPoint(x: 0, y: end), animated: false)
            settle()
        }
    }

    private func settle() {
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.4))
    }

    private func host() throws -> UICollectionView {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(state: state, runner: runner))
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
        }
        settle()
        settle()
        return try XCTUnwrap(Self.list(in: window))
    }

    private static func list(in view: UIView) -> UICollectionView? {
        (view as? UICollectionView) ?? view.subviews.lazy.compactMap { list(in: $0) }.first
    }
}
