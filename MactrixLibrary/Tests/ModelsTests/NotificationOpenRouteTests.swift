@testable import Models
import Testing

/// MATRIX-287: what a tap on an iOS notification opens.
struct NotificationOpenRouteTests {
    private static let roomId = "!dm:davlin.io"
    private static let memberRoomId = "!slack:davlin.io"
    private static let merged = MergedChatDocument(merges: [
        MergedChat(id: "m-seth", name: "Seth", rooms: [memberRoomId, "!gchat:davlin.io"]),
    ])

    private static func route(
        _ target: NotificationTarget,
        knowsRoom: Bool = true,
        hasReadMergedChats: Bool = true,
        isRoomListLoaded: Bool = true,
        document: MergedChatDocument = merged,
        screen: ForegroundScreen = .chatList
    ) -> NotificationOpenRoute {
        NotificationOpenRoute.make(
            target: target,
            knowsRoom: knowsRoom,
            hasReadMergedChats: hasReadMergedChats,
            isRoomListLoaded: isRoomListLoaded,
            document: document,
            screen: screen
        )
    }

    // MARK: Rooms

    @Test func roomIdOnlyOpensTheRoom() {
        #expect(Self.route(NotificationTarget(roomId: Self.roomId)) == .open(.room(Self.roomId), focus: nil))
    }

    @Test func mainTimelineMessageOpensTheRoomWithNoFocus() {
        let target = NotificationTarget(roomId: Self.roomId, eventId: "$message")
        #expect(Self.route(target) == .open(.room(Self.roomId), focus: nil))
    }

    @Test func memberRoomOpensItsMergedChat() {
        let target = NotificationTarget(roomId: Self.memberRoomId, eventId: "$message")
        #expect(Self.route(target) == .open(.merged("m-seth"), focus: nil))
    }

    // MARK: Threads

    @Test func threadMessageOpensTheThreadAtTheMessage() {
        let target = NotificationTarget(roomId: Self.roomId, eventId: "$reply", threadRoot: "$root")
        let focus = MatrixLinkEventFocus(roomId: Self.roomId, eventId: "$reply", threadRootId: "$root")
        #expect(Self.route(target) == .open(.room(Self.roomId), focus: focus))
    }

    @Test func threadMessageInAMemberRoomOpensTheMemberThreadInTheMergedChat() {
        let target = NotificationTarget(roomId: Self.memberRoomId, eventId: "$reply", threadRoot: "$root")
        let focus = MatrixLinkEventFocus(roomId: Self.memberRoomId, eventId: "$reply", threadRootId: "$root")
        #expect(Self.route(target) == .open(.merged("m-seth"), focus: focus))
    }

    @Test func threadRootWithNoEventOpensTheThreadAtItsRoot() {
        let target = NotificationTarget(roomId: Self.roomId, threadRoot: "$root")
        let focus = MatrixLinkEventFocus(roomId: Self.roomId, eventId: "$root", threadRootId: "$root")
        #expect(Self.route(target) == .open(.room(Self.roomId), focus: focus))
    }

    @Test func messageThatIsItsOwnThreadRootOpensOnlyTheChat() {
        let target = NotificationTarget(roomId: Self.roomId, eventId: "$root", threadRoot: "$root")
        #expect(Self.route(target) == .open(.room(Self.roomId), focus: nil))
    }

    // MARK: A thread on screen (MATRIX-298)

    /// The chat is open under the thread, so the route names the message:
    /// the chat scrolls to it and closes the thread.
    @Test func messageOfTheChatUnderAnOpenThreadLeavesTheThread() {
        let target = NotificationTarget(roomId: Self.roomId, eventId: "$message")
        let focus = MatrixLinkEventFocus(roomId: Self.roomId, eventId: "$message")
        let screen = ForegroundScreen.thread(roomId: Self.roomId, rootEventId: "$root")
        #expect(Self.route(target, screen: screen) == .open(.room(Self.roomId), focus: focus))
    }

    @Test func messageOfAMergedChatUnderAnOpenThreadLeavesTheThread() {
        let target = NotificationTarget(roomId: Self.memberRoomId, eventId: "$message")
        let focus = MatrixLinkEventFocus(roomId: Self.memberRoomId, eventId: "$message")
        let screen = ForegroundScreen.thread(roomId: Self.memberRoomId, rootEventId: "$root")
        #expect(Self.route(target, screen: screen) == .open(.merged("m-seth"), focus: focus))
    }

    @Test func messageOfAnotherChatOpensThatChatFromAThread() {
        let target = NotificationTarget(roomId: Self.roomId, eventId: "$message")
        let screen = ForegroundScreen.thread(roomId: "!other:davlin.io", rootEventId: "$root")
        #expect(Self.route(target, screen: screen) == .open(.room(Self.roomId), focus: nil))
    }

    // MARK: Unknown rooms

    @Test func unknownRoomStaysOnTheRoomListAfterTheListLoaded() {
        let target = NotificationTarget(roomId: "!gone:davlin.io", eventId: "$message")
        #expect(Self.route(target, knowsRoom: false) == .roomList)
    }

    @Test func unknownRoomWaitsWhileTheListLoads() {
        let target = NotificationTarget(roomId: "!new:davlin.io")
        #expect(Self.route(target, knowsRoom: false, hasReadMergedChats: false, isRoomListLoaded: false) == .wait)
        #expect(Self.route(target, knowsRoom: false, hasReadMergedChats: true, isRoomListLoaded: false) == .wait)
    }

    // MARK: Readiness

    @Test func knownRoomWaitsForTheMergedChats() {
        // A member room must not open on its own before the merges are read.
        let target = NotificationTarget(roomId: Self.memberRoomId)
        #expect(Self.route(target, hasReadMergedChats: false, isRoomListLoaded: false) == .wait)
    }

    @Test func knownRoomOpensOnceTheMergedChatsAreRead() {
        let target = NotificationTarget(roomId: Self.memberRoomId)
        #expect(Self.route(target, hasReadMergedChats: true, isRoomListLoaded: false) == .open(.merged("m-seth"), focus: nil))
    }

    @Test func loadedRoomListOpensAKnownRoomWhenTheMergedChatsCannotBeRead() {
        let target = NotificationTarget(roomId: Self.roomId)
        let route = Self.route(target, hasReadMergedChats: false, isRoomListLoaded: true, document: MergedChatDocument())
        #expect(route == .open(.room(Self.roomId), focus: nil))
    }

    // MARK: Inbox

    @Test func emptyInboxGivesNoRoute() {
        var inbox = NotificationOpenInbox()
        #expect(inbox.take(isListOnScreen: true) { _ in .roomList } == nil)
    }

    @Test func tapBeforeTheSessionIsReadyWaitsUntilTheRoomIsKnown() {
        let target = NotificationTarget(roomId: Self.roomId, eventId: "$message")
        var inbox = NotificationOpenInbox()
        // The tap launched the app: no session, no scene yet.
        inbox.receive(target)
        #expect(inbox.pending == target)

        // The session exists, the room list loads, the room is not known.
        let early = inbox.take(isListOnScreen: true) {
            Self.route($0, knowsRoom: false, hasReadMergedChats: false, isRoomListLoaded: false)
        }
        #expect(early == .wait)
        #expect(inbox.pending == target)

        // The merged chats are read and the store has the room.
        let ready = inbox.take(isListOnScreen: true) { Self.route($0, knowsRoom: true, hasReadMergedChats: true, isRoomListLoaded: false) }
        #expect(ready == .open(.room(Self.roomId), focus: nil))
        #expect(inbox.pending == nil)
        #expect(inbox.take(isListOnScreen: true) { Self.route($0) } == nil)
    }

    /// MATRIX-298: sync can bring the room a moment after the push.
    @Test func roomListDecisionWaitsForTheRoom() {
        let target = NotificationTarget(roomId: Self.roomId)
        var inbox = NotificationOpenInbox()
        inbox.receive(target)
        #expect(inbox.take(isListOnScreen: true) { Self.route($0, knowsRoom: false) } == .roomList)
        #expect(inbox.roomWaitID == inbox.tapID)
        // The app goes to the list one time.
        #expect(inbox.take(isListOnScreen: true) { Self.route($0, knowsRoom: false) } == nil)
        #expect(inbox.pending == target)
        #expect(inbox.take(isListOnScreen: true) { Self.route($0) } == .open(.room(Self.roomId), focus: nil))
        #expect(inbox.pending == nil)
        #expect(inbox.roomWaitID == nil)
    }

    /// The app can decide the tap at once: it acts on each screen.
    @Test func newTapActsWithAChatOnScreen() {
        for isKnown in [true, false] {
            var inbox = NotificationOpenInbox()
            inbox.receive(NotificationTarget(roomId: Self.roomId))
            let route = inbox.take(isListOnScreen: false) { Self.route($0, knowsRoom: isKnown) }
            #expect(route == (isKnown ? .open(.room(Self.roomId), focus: nil) : .roomList))
        }
    }

    /// The app decides the tap later: it goes when the list is not on screen.
    @Test(arguments: [NotificationOpenRoute.open(.room(Self.roomId), focus: nil), .roomList])
    func lateTapActsOnlyOnTheList(route: NotificationOpenRoute) {
        for isListOnScreen in [true, false] {
            var inbox = NotificationOpenInbox()
            inbox.receive(NotificationTarget(roomId: Self.roomId))
            #expect(inbox.take(isListOnScreen: false) { _ in .wait } == .wait)
            #expect(inbox.take(isListOnScreen: false) { _ in .wait } == .wait)
            #expect(inbox.take(isListOnScreen: isListOnScreen) { _ in route } == (isListOnScreen ? route : nil))
            if !isListOnScreen { #expect(inbox.pending == nil) }
        }
    }

    /// The app goes to the list, and Settings takes time to close.
    @Test func tapStaysOnItsWayToTheList() {
        var inbox = NotificationOpenInbox()
        inbox.receive(NotificationTarget(roomId: Self.roomId))
        #expect(inbox.take(isListOnScreen: false) { _ in .roomList } == .roomList)
        #expect(inbox.take(isListOnScreen: false) { Self.route($0) } == nil)
        #expect(inbox.pending != nil)
        inbox.reachedList()
        #expect(inbox.take(isListOnScreen: false) { Self.route($0) } == nil)
        #expect(inbox.pending == nil)
    }

    /// Each tap has its own wait, also two taps on one notification.
    @Test(arguments: [Self.roomId, "!other:davlin.io"])
    func secondTapStartsItsOwnWait(secondRoomId: String) throws {
        var inbox = NotificationOpenInbox()
        inbox.receive(NotificationTarget(roomId: Self.roomId))
        _ = inbox.take(isListOnScreen: true) { Self.route($0, knowsRoom: false) }
        let first = try #require(inbox.roomWaitID)

        inbox.receive(NotificationTarget(roomId: secondRoomId))
        #expect(inbox.tapID != first)
        #expect(inbox.roomWaitID == nil)
        #expect(inbox.take(isListOnScreen: true) { Self.route($0, knowsRoom: false) } == .roomList)
        let second = try #require(inbox.roomWaitID)
        #expect(second != first)

        // The end of the first wait does not take the second tap.
        inbox.endRoomWait(of: first)
        #expect(inbox.pending?.roomId == secondRoomId)
        inbox.endRoomWait(of: second)
        #expect(inbox.pending == nil)
    }

    @Test func newerTapReplacesAnOlderOne() {
        var inbox = NotificationOpenInbox()
        inbox.receive(NotificationTarget(roomId: "!old:davlin.io"))
        inbox.receive(NotificationTarget(roomId: Self.roomId))
        #expect(inbox.take(isListOnScreen: true) { Self.route($0) } == .open(.room(Self.roomId), focus: nil))
    }
}
