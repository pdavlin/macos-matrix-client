import Foundation
@testable import Models
import Testing

private typealias Kit = InAppMessageKit

/// MATRIX-298: what a scene shows, and which place draws its banner.
@MainActor
struct InAppMessageSceneTests {
    // MARK: The message

    @Test func senderShowsOnlyWhenItAddsSomething() {
        #expect(Kit.message().sender == "Ada")
        #expect(Kit.message().spokenText == "Design, Ada: Hi")
        #expect(Kit.message(sender: "").sender == nil)
        #expect(Kit.message(sender: "design").sender == nil)
        #expect(Kit.message(sender: "").spokenText == "Design: Hi")
    }

    // MARK: The screen

    @Test func threadAndSettingsCoverTheChat() {
        let scene = InAppMessageScene()
        #expect(scene.screen == .chatList)
        scene.showChat(.room("!a"))
        #expect(scene.screen == .chat(.room("!a")))
        scene.appeared(Kit.thread("!a"))
        #expect(scene.screen == .thread(roomId: "!a", rootEventId: "$r"))
        scene.appeared(.screen(.settings))
        #expect(scene.screen == .settings)
        scene.disappeared(.screen(.settings))
        scene.disappeared(Kit.thread("!a"))
        #expect(scene.screen == .chat(.room("!a")))
        scene.showChat(nil)
        #expect(scene.screen == .chatList)
    }

    /// A tap on a banner over a thread opens another chat. SwiftUI reports
    /// the chat under the thread after the new chat.
    @Test func chatThatAppearsLateDoesNotCount() {
        let scene = InAppMessageScene()
        scene.showChat(.room("!a"))
        scene.appeared(Kit.thread("!a"))
        scene.showChat(.room("!b"))
        scene.disappeared(Kit.thread("!a"))
        scene.appeared(.screen(.chat(.room("!b"))))
        scene.appeared(.screen(.chat(.room("!a"))))
        #expect(scene.screen == .chat(.room("!b")))
    }

    @Test func newThreadStaysWhenTheOldOneLeavesAfterIt() {
        let scene = InAppMessageScene()
        scene.showChat(.room("!a"))
        scene.appeared(Kit.thread("!a"))
        scene.showChat(.room("!b"))
        scene.appeared(Kit.thread("!b"))
        scene.disappeared(Kit.thread("!a"))
        #expect(scene.screen == .thread(roomId: "!b", rootEventId: "$r"))
    }

    /// A back swipe from a thread that the user cancels. SwiftUI reports
    /// only the chat under it, which appears and disappears again.
    @Test func cancelledBackSwipeKeepsTheThread() {
        let (scene, _) = Kit.scene(Kit.chat("!a"), Kit.thread("!a"))
        scene.showChat(.room("!a"))
        scene.appeared(Kit.thread("!a"))
        scene.appeared(Kit.chat("!a"))
        scene.disappeared(Kit.chat("!a"))
        #expect(scene.screen == .thread(roomId: "!a", rootEventId: "$r"))
        // A message in the main chat, which the thread covers.
        #expect(!scene.shows(Kit.message().target, document: MergedChatDocument()))
        scene.show(Kit.message())
        #expect(scene.message(at: Kit.thread("!a")) != nil)
    }

    /// The media viewer keeps the rule of its chat and draws the banner.
    @Test func mediaViewerKeepsTheScreenUnderIt() {
        let scene = InAppMessageScene()
        scene.showChat(.room("!a"))
        #expect(scene.places == [Kit.chat("!a")])
        scene.appeared(.mediaViewer)
        #expect(scene.screen == .chat(.room("!a")))
        #expect(scene.places == [.mediaViewer])
        scene.disappeared(.mediaViewer)
        #expect(scene.places == [Kit.chat("!a")])
    }

    // MARK: The chat list

    @Test func drawerCoversTheRowsAndShowsTheBanner() {
        let (scene, _) = Kit.scene(.screen(.chatList), .drawer)
        scene.showList(rowIds: ["!a"], showsSearchResults: false)
        let target = Kit.message().target
        #expect(scene.shows(target, document: MergedChatDocument()))
        scene.appeared(.drawer)
        #expect(!scene.shows(target, document: MergedChatDocument()))
        scene.show(Kit.message())
        #expect(scene.message(at: .drawer) != nil)
        #expect(scene.message(at: .screen(.chatList)) == nil)
        // The drawer closes at once: the row shows the message.
        scene.disappeared(.drawer)
        #expect(scene.message == nil)
        #expect(!scene.isWaiting)
    }

    /// An iPad with no chat open: the banner is over the empty side when the
    /// sidebar is hidden. One place draws it.
    @Test func hiddenSidebarShowsTheBannerOverTheEmptySide() {
        let (scene, hosts) = Kit.scene(.screen(.chatList), .emptyDetail)
        scene.showList(rowIds: ["!a"], showsSearchResults: false)
        let target = Kit.message().target
        #expect(scene.shows(target, document: MergedChatDocument()))
        hosts[0].isOnScreen = false
        #expect(!scene.shows(target, document: MergedChatDocument()))
        scene.show(Kit.message())
        #expect(scene.message(at: .emptyDetail) != nil)
        #expect(scene.message(at: .screen(.chatList)) == nil)
        #expect(hosts[0].alerted.isEmpty)
    }

    /// The list loads or sorts again while the banner shows.
    @Test func rowThatComesLaterDoesNotCutTheBannerShort() {
        let (scene, _) = Kit.scene(.screen(.chatList))
        scene.show(Kit.message())
        scene.showList(rowIds: ["!a"], showsSearchResults: false)
        scene.advance(by: .seconds(2))
        #expect(scene.message != nil)
    }

    // MARK: The tapped room is not known yet

    private nonisolated static let open = NotificationOpenRoute.open(.room("!a"), focus: nil)

    /// The tap goes to the list, and the room comes while the list shows.
    @Test func tappedRoomOpensFromTheList() {
        let scene = InAppMessageScene()
        scene.showChat(.room("!b"))
        scene.appeared(.screen(.settings))
        scene.open(Kit.message())
        #expect(scene.takeTap { _ in .roomList } == .roomList)
        // The shell closes the chat first, and Settings later.
        scene.showChat(nil)
        #expect(scene.takeTap { _ in Self.open } == nil)
        scene.disappeared(.screen(.settings))
        #expect(scene.takeTap { _ in Self.open } == Self.open)
    }

    /// While the tap waits on the list, the user opens something.
    @Test(arguments: [.screen(.chat(.room("!b"))), .screen(.settings), .mediaViewer, .drawer, nil] as [InAppMessagePlace?])
    func tappedRoomDoesNotOpenOverAnotherScreen(place: InAppMessagePlace?) {
        let scene = InAppMessageScene()
        scene.open(Kit.message())
        #expect(scene.takeTap { _ in .roomList } == .roomList)
        switch place {
        case let .screen(.chat(chat)): scene.showChat(chat)
        case let place?: scene.appeared(place)
        case nil: scene.showSearch(true)
        }
        #expect(scene.takeTap { _ in Self.open } == nil)
        #expect(scene.opened.pending == nil)
    }

    /// The room list loads again (`recovering`), so the tap is not decided.
    /// The user stays in the chat and writes. The list then runs.
    @Test(arguments: [Self.open, .roomList])
    func undecidedTapLeavesTheOpenChatAlone(route: NotificationOpenRoute) {
        let scene = InAppMessageScene()
        scene.showChat(.room("!b"))
        scene.open(Kit.message())
        #expect(scene.takeTap { _ in .wait } == .wait)
        #expect(scene.takeTap { _ in route } == nil)
        #expect(scene.opened.pending == nil)
    }

    /// The tap launched the app.
    @Test func undecidedTapOpensFromTheList() {
        let scene = InAppMessageScene()
        scene.open(Kit.message())
        #expect(scene.takeTap { _ in .wait } == .wait)
        #expect(scene.takeTap { _ in Self.open } == Self.open)
    }

    // MARK: Two scenes

    @Test func eachActiveSceneDecidesFromItsOwnScreen() {
        let center = InAppMessageCenter()
        let pairs = ["!a", "!b", "!c", "!b"].map { (roomId: $0, scene: Kit.scene(Kit.chat($0))) }
        for (roomId, (scene, _)) in pairs {
            scene.showChat(.room(roomId))
            center.add(scene)
        }
        let (same, covered, other, hidden) = (pairs[0].scene, pairs[1].scene, pairs[2].scene, pairs[3].scene)
        covered.1[0].isCovered = true
        hidden.0.phase = .background
        let push = ForegroundPush(target: NotificationTarget(roomId: "!a", eventId: "$e"))
        #expect(center.presentation(of: push, document: MergedChatDocument()) == .app)
        center.show(Kit.message(), for: push, document: MergedChatDocument())

        #expect(same.0.message == nil)
        #expect(covered.0.isWaiting)
        #expect(other.0.message != nil)
        #expect(!hidden.0.isWaiting && hidden.0.message == nil)
        // One haptic and one announcement, from the scene that shows it.
        #expect(other.1[0].alerted.count == 1)
        covered.1[0].isCovered = false
        covered.0.advance(by: .milliseconds(200))
        #expect(covered.0.message != nil)
        #expect(covered.1[0].alerted.isEmpty)
    }

    @Test func removedAndBackgroundScenesLeaveThePushToTheSystem() {
        let center = InAppMessageCenter()
        let scene = InAppMessageScene()
        let push = ForegroundPush(target: NotificationTarget(roomId: "!a"))
        scene.phase = .active
        center.add(scene)
        #expect(center.presentation(of: push, document: MergedChatDocument()) == .app)
        scene.phase = .background
        #expect(center.presentation(of: push, document: MergedChatDocument()) == .system)
        scene.phase = .active
        center.remove(scene)
        #expect(center.presentation(of: push, document: MergedChatDocument()) == .system)
    }

    // MARK: The swipe

    @Test func swipeUpTakesTheBannerAway() {
        #expect(InAppMessageSwipe.dismisses(translation: -30, predictedEnd: -30))
        #expect(InAppMessageSwipe.dismisses(translation: -10, predictedEnd: -200))
        #expect(!InAppMessageSwipe.dismisses(translation: -10, predictedEnd: -20))
        #expect(!InAppMessageSwipe.dismisses(translation: 60, predictedEnd: -200))
        #expect(InAppMessageSwipe.offset(translation: -12) == -12)
        #expect(InAppMessageSwipe.offset(translation: 12) == 0)
    }
}
