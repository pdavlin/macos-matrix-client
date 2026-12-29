@testable import Core
import Foundation
import Models
import Testing

/// MATRIX-330: the Mac's `room.open` source, the XCTest guard, and the
/// sign-in cleanup that keeps the analytics folder.
@MainActor
struct AnalyticsWiringTests {
    private static let room = ChatSelection.room("!r:example.org")
    private static let other = ChatSelection.room("!o:example.org")

    @Test func theOpenSourceIsTakenOnceForItsSelection() {
        let state = WindowState()
        state.open(Self.room, from: .quickSwitcher)
        #expect(state.takeOpenSource(for: Self.room) == .quickSwitcher)
        #expect(state.takeOpenSource(for: Self.room) == .other)
    }

    /// A selection that came another way than the noted one is `other`.
    @Test func aSelectionWithNoNoteIsOther() {
        let state = WindowState()
        state.open(Self.room, from: .notification)
        state.chatSelection = Self.other
        #expect(state.takeOpenSource(for: Self.other) == .other)
    }

    @Test func searchAndRestoreAreNoted() {
        let state = WindowState()
        state.noteOpenSource(.search, for: Self.room)
        #expect(state.takeOpenSource(for: Self.room) == .search)
        state.restore(WindowStateSnapshot(chatSelection: Self.other))
        #expect(state.takeOpenSource(for: Self.other) == .restore)
    }

    @Test func aSingleRoomWindowIsWindow() {
        let state = WindowState(singleRoomId: "!r:example.org")
        #expect(state.takeOpenSource(for: Self.room) == .window)
    }

    @Test(arguments: [
        (ChatOpenSource.click, AnalyticsEvent.RoomOpenSource.sidebar),
        (.listKeyboard, .sidebar),
        (.returnKey, .sidebar),
        (.quickSwitcher, .quickSwitcher),
        (.notification, .notification),
        (.link, .deepLink),
        (.shortcut, .shortcut),
        (.inboxFlow, .inboxFlow),
        (.newChat, .newChat),
        (.unknown, .other),
    ])
    func chatOpenSourcesMap(source: ChatOpenSource, expected: AnalyticsEvent.RoomOpenSource) {
        #expect(AnalyticsEvent.RoomOpenSource(source) == expected)
    }

    /// An XCTest host never starts the recorder, so no test records or
    /// uploads.
    @Test func anXCTestHostStartsNothing() {
        AnalyticsSetup.start(environment: ["XCTestConfigurationFilePath": "/tmp/x"])
        #expect(!AnalyticsRecorder.shared.isEnabled)
    }

    /// An offline launch fails every image, and a new device can fail to
    /// decrypt hundreds of events: one event for each area and code in a
    /// minute.
    @Test func errorsAreThrottledByAreaAndCode() {
        let start = ContinuousClock.now
        let offline = AnalyticsErrorCode(error: NSError(domain: "offline\(UUID().uuidString)", code: 1))
        let other = AnalyticsErrorCode(error: NSError(domain: "other\(UUID().uuidString)", code: 1))
        let throttle = AnalyticsErrorThrottle()
        #expect(throttle.allows(area: .media, code: offline, now: start))
        #expect(!throttle.allows(area: .media, code: offline, now: start + .seconds(30)))
        #expect(throttle.allows(area: .decryption, code: offline, now: start + .seconds(30)))
        #expect(throttle.allows(area: .media, code: other, now: start + .seconds(30)))
        #expect(throttle.allows(area: .media, code: offline, now: start + .seconds(61)))
    }

    /// The sign-in cleanup removes orphan session stores, not the analytics
    /// folder beside them.
    @Test func theOrphanCleanupKeepsTheAnalyticsFolder() throws {
        let parent = FileManager.default.temporaryDirectory.appending(component: "AnalyticsWiringTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: parent) }
        for name in ["kept-store", "orphan-store", AnalyticsSetup.folderName] {
            try FileManager.default.createDirectory(at: parent.appending(component: name), withIntermediateDirectories: true)
        }
        MatrixClient.removeOrphanedStores(keeping: "kept-store", in: [parent])
        let left = try FileManager.default.contentsOfDirectory(atPath: parent.path(percentEncoded: false)).sorted()
        #expect(left == [AnalyticsSetup.folderName, "kept-store"])
    }
}
