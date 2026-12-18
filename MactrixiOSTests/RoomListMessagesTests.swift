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
        settle(list, "The note") { list.adjustedContentInset.bottom >= empty + 44 }
        let note = list.adjustedContentInset.bottom
        XCTAssertGreaterThanOrEqual(note - empty, 44, "The note")

        state.line = .offline
        settle(list, "The sync line") { list.adjustedContentInset.bottom >= note + 44 }
        let noteAndLine = list.adjustedContentInset.bottom
        XCTAssertGreaterThanOrEqual(noteAndLine - note, 44, "The sync line under the note")

        // The failure is in the sync line, so the bar keeps its height: its
        // text is the sign that the failure came.
        AccessibilityElements.setAutomation(true)
        defer { AccessibilityElements.setAutomation(false) }
        let window = try XCTUnwrap(list.window)
        await failToMute()
        settle(list, "The failure") {
            AccessibilityElements.all(in: window).contains { $0.label.contains("Nora") }
        }
        XCTAssertEqual(list.adjustedContentInset.bottom, noteAndLine, accuracy: 0.5, "A failure has the place of the sync line")
    }

    func testTheBarGoesWithItsMessage() throws {
        let list = try host()
        let empty = list.adjustedContentInset.bottom

        state.line = .offline
        settle(list, "The sync line") { list.adjustedContentInset.bottom >= empty + 44 }
        state.line = .hidden
        settle(list, "No sync line") { abs(list.adjustedContentInset.bottom - empty) <= 0.5 }

        XCTAssertEqual(list.adjustedContentInset.bottom, empty, accuracy: 0.5)
    }

    /// At the end of the list, the rows move up with the bar.
    func testTheLastChatStaysOverTheBarWhenAMessageComes() async throws {
        let list = try host()
        scrollToEnd(of: list)
        XCTAssertEqual(try XCTUnwrap(gapUnderTheLastChat(in: list)), 0, accuracy: 1)

        let empty = list.adjustedContentInset.bottom
        state.line = .offline
        settle(list, "The sync line") { list.adjustedContentInset.bottom >= empty + 44 && isOverTheBar(list) }
        XCTAssertEqual(try XCTUnwrap(gapUnderTheLastChat(in: list)), 0, accuracy: 1, "The sync line")

        let line = list.adjustedContentInset.bottom
        await archive()
        settle(list, "The note") { list.adjustedContentInset.bottom >= line + 44 && isOverTheBar(list) }
        XCTAssertEqual(try XCTUnwrap(gapUnderTheLastChat(in: list)), 0, accuracy: 1, "The note over the sync line")
    }

    /// A second message during the 0.2 s scroll of the first: the rows also
    /// move up with it. Before the fix the scroll stopped at the first bar,
    /// and the note covered the last chat (MATRIX-322 follow-up).
    func testTheLastChatStaysOverTheBarWhenASecondMessageComesDuringTheScroll() async throws {
        let (list, line) = try listDuringTheScrollForTheSyncLine()

        await archive()
        settle(list, "The note") { list.adjustedContentInset.bottom >= line + 44 && isOverTheBar(list) }
        XCTAssertEqual(try XCTUnwrap(gapUnderTheLastChat(in: list)), 0, accuracy: 1, "The note during the scroll")
    }

    /// A scroll to the top during the scroll to the end, as from a tap on the
    /// status bar or from VoiceOver: a message after it does not take the
    /// list back to its end.
    func testAMessageAfterAScrollToTheTopDuringTheScrollToTheEndDoesNotMoveTheRows() async throws {
        let (list, line) = try listDuringTheScrollForTheSyncLine()
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: true)
        settle(list, "The top")
        let place = list.contentOffset.y

        await archive()
        settle(list, "The note") { list.adjustedContentInset.bottom >= line + 44 }
        XCTAssertEqual(list.contentOffset.y, place, accuracy: 0.5)
    }

    /// The same for a jump with no animation.
    func testAMessageAfterAJumpDuringTheScrollToTheEndDoesNotMoveTheRows() async throws {
        let (list, line) = try listDuringTheScrollForTheSyncLine()
        list.setContentOffset(CGPoint(x: 0, y: 200), animated: false)
        settle(list, "The jump")
        let place = list.contentOffset.y

        await archive()
        settle(list, "The note") { list.adjustedContentInset.bottom >= line + 44 }
        XCTAssertEqual(list.contentOffset.y, place, accuracy: 0.5)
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
        settle(list, "The offset")
        let place = list.contentOffset.y
        let empty = list.adjustedContentInset.bottom

        state.line = .offline
        await archive()
        settle(list, "The note and the sync line") { list.adjustedContentInset.bottom >= empty + 88 }

        XCTAssertEqual(list.contentOffset.y, place, accuracy: 0.5)
    }

    /// The space between the last row and the bar, or nil when the last chat
    /// is not on the screen. Negative: the bar covers the row.
    private func gapUnderTheLastChat(in list: UICollectionView) -> CGFloat? {
        guard list.numberOfSections > 0,
              let last = list.visibleCells.max(by: { $0.frame.maxY < $1.frame.maxY }),
              list.indexPath(for: last)?.item == list.numberOfItems(inSection: list.numberOfSections - 1) - 1
        else { return nil }
        return list.bounds.maxY - list.adjustedContentInset.bottom - last.frame.maxY
    }

    private func isOverTheBar(_ list: UICollectionView) -> Bool {
        gapUnderTheLastChat(in: list).map { abs($0) <= 1 } ?? false
    }

    private func scrollToEnd(of list: UICollectionView) {
        settle(list, "The end of the list") {
            let end = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height
            guard abs(list.contentOffset.y - end) <= 0.5 else {
                list.setContentOffset(CGPoint(x: 0, y: end), animated: false)
                return false
            }
            return gapUnderTheLastChat(in: list) != nil
        }
    }

    /// What a settled list keeps.
    private struct ListLayout: Equatable {
        let inset: UIEdgeInsets
        let offset: CGPoint
        let size: CGSize
        let lastRow: CGRect?

        init(_ list: UICollectionView) {
            inset = list.adjustedContentInset
            offset = list.contentOffset
            size = list.contentSize
            lastRow = list.visibleCells.max { $0.frame.maxY < $1.frame.maxY }?.frame
        }
    }

    /// Runs the main run loop in steps of 50 ms until `isDone` holds and the
    /// list does not move for `steps` steps in a row. Fails the test after
    /// 10 s. A fixed wait was too short on a slow CI machine: the bar and the
    /// scroll each animate for 0.2 s.
    private func settle(_ list: UICollectionView, _ what: String, steps: Int = 5, until isDone: () -> Bool = { true }) {
        let deadline = Date.now.addingTimeInterval(10)
        var layout = ListLayout(list)
        var still = 0
        while still < steps {
            guard Date.now < deadline else {
                XCTFail("\(what): the list did not settle in 10 s")
                return
            }
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.05))
            let now = ListLayout(list)
            let done = isDone()
            still = done && now == layout ? still + 1 : 0
            layout = now
        }
    }

    /// A list at its end that still scrolls for the sync line, which just
    /// came, and the height of the bar with the line. The scroll takes
    /// 0.2 s, and a slow machine can end it before the test sees the line:
    /// then the test tries again, and skips after 3 tries.
    private func listDuringTheScrollForTheSyncLine() throws -> (list: UICollectionView, line: CGFloat) {
        for _ in 0 ..< 3 {
            state.line = .hidden
            let list = try host()
            scrollToEnd(of: list)
            let empty = list.adjustedContentInset.bottom

            state.line = .offline
            run("The sync line", step: 0.01) { list.adjustedContentInset.bottom >= empty + 44 }
            if let gap = gapUnderTheLastChat(in: list), gap < -1 {
                return (list, list.adjustedContentInset.bottom)
            }
            list.window?.isHidden = true
        }
        throw XCTSkip("The scroll for the sync line ended before the test saw the line, 3 times.")
    }

    /// Runs the main run loop in steps until `isDone` holds. Fails the test
    /// after 10 s.
    private func run(_ what: String, step: TimeInterval = 0.05, until isDone: () -> Bool) {
        let deadline = Date.now.addingTimeInterval(10)
        while !isDone() {
            guard Date.now < deadline else {
                XCTFail("\(what): not in 10 s")
                return
            }
            RunLoop.main.run(until: Date.now.addingTimeInterval(step))
        }
    }

    private func host() throws -> UICollectionView {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(state: state, runner: runner))
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
        }
        run("The list") { Self.list(in: window)?.visibleCells.isEmpty == false }
        let list = try XCTUnwrap(Self.list(in: window))
        // Longer: the bars come after the rows.
        settle(list, "The launch", steps: 10)
        return list
    }

    private static func list(in view: UIView) -> UICollectionView? {
        (view as? UICollectionView) ?? view.subviews.lazy.compactMap { list(in: $0) }.first
    }
}
