import Models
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
        document: MergedChatDocument = merged
    ) -> NotificationOpenRoute {
        NotificationOpenRoute.make(
            target: target,
            knowsRoom: knowsRoom,
            hasReadMergedChats: hasReadMergedChats,
            isRoomListLoaded: isRoomListLoaded,
            document: document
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
        #expect(inbox.take { _ in .roomList } == nil)
    }

    @Test func tapBeforeTheSessionIsReadyWaitsUntilTheRoomIsKnown() {
        let target = NotificationTarget(roomId: Self.roomId, eventId: "$message")
        var inbox = NotificationOpenInbox()
        // The tap launched the app: no session, no scene yet.
        inbox.receive(target)
        #expect(inbox.pending == target)

        // The session exists, the room list loads, the room is not known.
        let early = inbox.take { Self.route($0, knowsRoom: false, hasReadMergedChats: false, isRoomListLoaded: false) }
        #expect(early == .wait)
        #expect(inbox.pending == target)

        // The merged chats are read and the store has the room.
        let ready = inbox.take { Self.route($0, knowsRoom: true, hasReadMergedChats: true, isRoomListLoaded: false) }
        #expect(ready == .open(.room(Self.roomId), focus: nil))
        #expect(inbox.pending == nil)
        #expect(inbox.take { Self.route($0) } == nil)
    }

    @Test func roomListDecisionClearsTheTap() {
        var inbox = NotificationOpenInbox()
        inbox.receive(NotificationTarget(roomId: "!gone:davlin.io"))
        #expect(inbox.take { Self.route($0, knowsRoom: false) } == .roomList)
        #expect(inbox.pending == nil)
    }

    @Test func newerTapReplacesAnOlderOne() {
        var inbox = NotificationOpenInbox()
        inbox.receive(NotificationTarget(roomId: "!old:davlin.io"))
        inbox.receive(NotificationTarget(roomId: Self.roomId))
        #expect(inbox.take { Self.route($0) } == .open(.room(Self.roomId), focus: nil))
    }
}
