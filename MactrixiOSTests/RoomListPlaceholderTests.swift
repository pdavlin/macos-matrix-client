import Core
@testable import MactrixiOS
import MatrixRustSDK
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-297: the placeholder rows of the launch: when they show, when the
/// sync line shows over them, and that they have the metrics of the real
/// rows.
@MainActor
final class RoomListPlaceholderTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    // MARK: When the placeholder shows

    /// Every state but `running` loads while the room list never ran. The
    /// SDK keeps `error` and `terminated` when sync restarts, until the
    /// first good response.
    func testTheFirstLoadShowsThePlaceholder() {
        for state in [RoomListServiceState.initial, .settingUp, .recovering, .error, .terminated] {
            XCTAssertTrue(RoomListLoading.showsPlaceholder(state, hasRun: false), "\(state)")
        }
        XCTAssertTrue(RoomListLoading.showsPlaceholder(nil, hasRun: false))
    }

    /// Loading ended: an empty list shows the filter's empty state.
    func testALoadedListShowsNoPlaceholder() {
        XCTAssertFalse(RoomListLoading.showsPlaceholder(.running, hasRun: false))
        XCTAssertFalse(RoomListLoading.showsPlaceholder(.running, hasRun: true))
    }

    /// An empty filter keeps its empty state when sync restarts or goes
    /// offline after the first load.
    func testALaterRestartShowsNoPlaceholder() {
        for state in [RoomListServiceState.initial, .settingUp, .recovering, .error, .terminated] {
            XCTAssertFalse(RoomListLoading.showsPlaceholder(state, hasRun: true), "\(state)")
        }
    }

    // MARK: The sync line of the first load

    func testANormalFirstLoadShowsNoSyncLine() {
        XCTAssertEqual(line(.stopped, firstLoadIsLong: false), .hidden)
        XCTAssertEqual(line(.connecting, firstLoadIsLong: false), .hidden)
        XCTAssertEqual(line(.hidden, firstLoadIsLong: false), .hidden)
    }

    /// The SDK reports that sync runs while its requests fail, so a long
    /// first load shows "Connecting…" also with no line from the client.
    func testALongFirstLoadShowsConnecting() {
        XCTAssertEqual(line(.hidden, firstLoadIsLong: true), .connecting)
        XCTAssertEqual(line(.stopped, firstLoadIsLong: true), .connecting)
        XCTAssertEqual(line(.connecting, firstLoadIsLong: true), .connecting)
    }

    func testAFailedFirstLoadShowsItsLineAtOnce() {
        XCTAssertEqual(line(.offline, firstLoadIsLong: false), .offline)
        XCTAssertEqual(line(.error, firstLoadIsLong: false), .error)
    }

    /// Sync ran and stopped before the list loaded: the line keeps Retry.
    func testASyncThatStopsInTheFirstLoadShowsItsLineAtOnce() {
        let sync = RoomListSync(line: .stopped, isFirstLoad: true, syncHasRun: true) {}

        XCTAssertEqual(sync.shownLine(firstLoadIsLong: false), .stopped)
        XCTAssertEqual(sync.shownLine(firstLoadIsLong: true), .stopped)
    }

    /// MATRIX-304: a server that does not answer keeps the SDK `running`, so
    /// "Connecting…" has Retry. It has none before sync starts: the shell of
    /// the restore takes no touch, and there is nothing to restart.
    func testALongFirstLoadHasRetryWhileSyncRuns() {
        XCTAssertTrue(RoomListSync(line: .hidden, isFirstLoad: true) {}.canRetryConnecting(firstLoadIsLong: true))

        XCTAssertFalse(RoomListSync(line: .hidden, isFirstLoad: true) {}.canRetryConnecting(firstLoadIsLong: false))
        XCTAssertFalse(RoomListSync(line: .connecting, isFirstLoad: true) {}.canRetryConnecting(firstLoadIsLong: true))
        XCTAssertFalse(RoomListSync(line: .hidden) {}.canRetryConnecting(firstLoadIsLong: true))
    }

    func testAfterTheFirstLoadEveryLineShows() {
        for line in [SyncStatusLine.stopped, .connecting, .offline, .error, .hidden] {
            XCTAssertEqual(RoomListSync(line: line) {}.shownLine(firstLoadIsLong: false), line)
        }
    }

    private func line(_ line: SyncStatusLine, firstLoadIsLong: Bool) -> SyncStatusLine {
        RoomListSync(line: line, isFirstLoad: true) {}.shownLine(firstLoadIsLong: firstLoadIsLong)
    }

    // MARK: The start of the first load

    /// The restoring shell and the signed-in shell show one load.
    func testTheSignedInShellKeepsTheStartOfTheRestore() {
        let start = ContinuousClock.now
        var clock = FirstLoadClock()

        clock.show(.restoring, at: start)
        clock.show(.signedIn, at: start + .seconds(7))

        XCTAssertEqual(clock.start, start)
    }

    func testALaterSignInHasItsOwnStart() {
        let start = ContinuousClock.now
        var clock = FirstLoadClock()
        clock.show(.restoring, at: start)

        clock.show(.signedOut, at: start + .seconds(60))
        XCTAssertNil(clock.start)
        clock.show(.signedIn, at: start + .seconds(90))

        XCTAssertEqual(clock.start, start + .seconds(90))
    }

    /// A load in the background waits for the foreground, so it starts
    /// again there.
    func testAReturnFromTheBackgroundHasItsOwnStart() {
        let start = ContinuousClock.now
        var clock = FirstLoadClock()
        clock.show(.signedIn, at: start)

        clock.show(nil, at: start + .seconds(2))
        XCTAssertNil(clock.start)
        clock.show(.signedIn, at: start + .seconds(60))

        XCTAssertEqual(clock.start, start + .seconds(60))
    }

    func testTheFirstLoadIsLongAfterTheGrace() {
        let start = ContinuousClock.now

        XCTAssertFalse(RoomListSync.firstLoadIsLong(start: start, now: start + .seconds(4)))
        XCTAssertTrue(RoomListSync.firstLoadIsLong(start: start, now: start + .seconds(5)))
    }

    /// A shell that replaces another after the grace shows the line in its
    /// first frame. Its own timer would show it 5 seconds later.
    func testANewShellDoesNotCountTheGraceAgain() {
        XCTAssertEqual(firstLoadLineHeight(start: .now), 0)
        XCTAssertGreaterThan(firstLoadLineHeight(start: .now - .seconds(7)), 0)
    }

    private func firstLoadLineHeight(start: ContinuousClock.Instant) -> CGFloat {
        let line = RoomListSyncLine(sync: RoomListSync(line: .hidden, isFirstLoad: true) {})
            .environment(\.firstLoadStart, start)
        return UIHostingController(rootView: line).sizeThatFits(in: CGSize(width: 390, height: 844)).height
    }

    /// VoiceOver reads the restoring shell as one element: the sync line's
    /// text is its value.
    func testTheRestoringShellReadsItsSyncLine() {
        XCTAssertEqual(RestoringRoomNavigation.accessibilityValue(firstLoadIsLong: false), Text(verbatim: ""))
        XCTAssertNotEqual(RestoringRoomNavigation.accessibilityValue(firstLoadIsLong: true), Text(verbatim: ""))
    }

    // MARK: Touches

    /// The restoring shell shows the bars' controls, and no touch reaches
    /// them: the window's hit test finds no view in the hosting view.
    func testTheRestoringShellTakesNoTouch() throws {
        let window = try host(RestoringRoomNavigation(usesStack: true))
        let bar = try XCTUnwrap(Self.view(UINavigationBar.self, in: window))
        let settings = CGPoint(x: bar.frame.width - 38, y: bar.convert(bar.bounds, to: nil).minY + 22)

        for point in [settings, CGPoint(x: 195, y: 300), CGPoint(x: 56, y: 800), CGPoint(x: 250, y: 800)] {
            let hit = window.hitTest(point, with: nil)
            XCTAssertTrue(hit == nil || hit === window || hit === window.rootViewController?.view, "\(point): \(String(describing: hit))")
        }
    }

    /// A tap on a placeholder row opens nothing, where a real row opens its
    /// chat.
    func testAPlaceholderRowIsNotSelectable() throws {
        XCTAssertFalse(try firstRowIsSelectable(in: host(shell(rooms: [], isLoading: true))))
        XCTAssertTrue(try firstRowIsSelectable(in: host(shell(rooms: [Item(id: "!a", title: "Sam")], isLoading: false))))
    }

    private func firstRowIsSelectable(in window: UIWindow) throws -> Bool {
        let list = try XCTUnwrap(Self.view(UICollectionView.self, in: window))
        let cell = try XCTUnwrap(Self.firstRow(in: list))
        let path = try XCTUnwrap(list.indexPath(for: cell))
        return list.delegate?.collectionView?(list, shouldSelectItemAt: path) ?? true
    }

    // MARK: Metrics

    /// The first placeholder row is where the first real row is, with the
    /// same size, at the default and the largest text size.
    func testThePlaceholderRowsHaveTheMetricsOfTheRealRows() throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let placeholder = try firstRowFrame(rooms: [], isLoading: true, typeSize: size)
            let real = try firstRowFrame(rooms: [Item(id: "!a", title: "Sam")], isLoading: false, typeSize: size)

            XCTAssertEqual(placeholder.minX, real.minX, accuracy: 0.5, "\(size)")
            XCTAssertEqual(placeholder.minY, real.minY, accuracy: 0.5, "\(size)")
            XCTAssertEqual(placeholder.width, real.width, accuracy: 0.5, "\(size)")
            XCTAssertEqual(placeholder.height, real.height, accuracy: 0.5, "\(size)")
        }
    }

    private func firstRowFrame(rooms: [Item], isLoading: Bool, typeSize: DynamicTypeSize) throws -> CGRect {
        let window = try host(shell(rooms: rooms, isLoading: isLoading).dynamicTypeSize(typeSize))
        let list = try XCTUnwrap(Self.view(UICollectionView.self, in: window))
        let row = try XCTUnwrap(Self.firstRow(in: list))
        return row.convert(row.bounds, to: nil)
    }

    // MARK: - Hosting

    private func shell(rooms: [Item], isLoading: Bool) -> some View {
        RoomNavigationShell(rooms: rooms, isLoading: isLoading, imageLoader: nil, usesStack: true) { _ in
            EmptyView()
        }
    }

    /// Shows `view` in a window until its list has a row and settles.
    private func host(_ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
        }

        let deadline = Date.now.addingTimeInterval(10)
        while Self.view(UICollectionView.self, in: window).flatMap(Self.firstRow) == nil, Date.now < deadline {
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.05))
        }
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.3))
        return window
    }

    /// The top cell of the list: the first row. The section header is not a
    /// cell.
    private static func firstRow(in list: UICollectionView) -> UICollectionViewCell? {
        list.visibleCells.min { $0.frame.minY < $1.frame.minY }
    }

    private static func view<V: UIView>(_: V.Type, in view: UIView) -> V? {
        if let match = view as? V { return match }
        return view.subviews.lazy.compactMap { self.view(V.self, in: $0) }.first
    }
}
