import Foundation
@testable import Models
import Testing

/// MATRIX-298: a push that arrives while the iOS app is open.
@MainActor
struct ForegroundPushRuleTests {
    private static let seth = MergedChat(id: "m-seth", name: "Seth", rooms: ["!slack1", "!signal1"], avatarRoom: nil)
    private static let document = MergedChatDocument(merges: [seth])

    private static func push(_ roomId: String = "!a", thread: String? = nil, isQuiet: Bool = false) -> ForegroundPush {
        ForegroundPush(target: NotificationTarget(roomId: roomId, eventId: "$e", threadRoot: thread), isQuiet: isQuiet)
    }

    private static func system(
        _ push: ForegroundPush,
        active: [ForegroundScreen] = [],
        inactive: [ForegroundScreen] = []
    ) -> ForegroundPushPresentation {
        NotificationPresentation.foreground(push, activeScreens: active, inactiveScreens: inactive, document: document)
    }

    /// Whether a scene on `screen` shows the banner for `push`.
    private static func banner(
        _ push: ForegroundPush,
        on screen: ForegroundScreen,
        rows: Set<String> = [],
        showsSearchResults: Bool = false
    ) -> Bool {
        let (scene, host, center) = (InAppMessageScene(), FakeInAppMessageHost(), InAppMessageCenter())
        scene.phase = .active
        scene.showList(rowIds: rows, showsSearchResults: showsSearchResults)
        switch screen {
        case .chatList: break
        case let .chat(chat): scene.showChat(chat)
        case .thread, .settings:
            scene.showChat(.room("!b"))
            scene.appeared(.screen(screen))
        }
        scene.add(host, at: .screen(screen))
        center.add(scene)
        let message = InAppMessage(
            target: push.target ?? NotificationTarget(roomId: "!none"),
            chat: ChatListRowModel(id: "!a", title: "Design"),
            sender: "",
            text: "Hi"
        )
        center.show(message, for: push, document: document)
        return scene.message != nil
    }

    // MARK: The same chat

    @Test func sameChatShowsNothing() {
        #expect(Self.system(Self.push(), active: [.chat(.room("!a"))]) == .app)
        #expect(!Self.banner(Self.push(), on: .chat(.room("!a"))))
    }

    @Test func mergedChatShowsNothingForItsMembers() {
        #expect(!Self.banner(Self.push("!signal1"), on: .chat(.merged("m-seth"))))
    }

    @Test func threadReplyInTheOpenChatShowsNothing() {
        #expect(!Self.banner(Self.push(thread: "$root"), on: .chat(.room("!a"))))
    }

    // MARK: The chat list

    @Test func chatInTheListShowsNoBanner() {
        #expect(Self.system(Self.push(), active: [.chatList]) == .app)
        #expect(!Self.banner(Self.push(), on: .chatList, rows: ["!a", "!b"]))
    }

    /// Another filter, space, or label, a label hidden from the Inbox, an
    /// archived or snoozed chat, or a list that has not loaded.
    @Test(arguments: [["!b"], []] as [Set<String>])
    func chatThatTheListDoesNotHaveShowsTheBanner(rows: Set<String>) {
        #expect(Self.banner(Self.push(), on: .chatList, rows: rows))
    }

    @Test func mergedRowCountsForItsMembers() {
        #expect(!Self.banner(Self.push("!signal1"), on: .chatList, rows: ["m-seth"]))
        #expect(Self.banner(Self.push("!signal1"), on: .chatList, rows: ["!slack1"]))
        #expect(Self.banner(Self.push("!a"), on: .chatList, rows: ["m-seth"]))
    }

    /// A search result shows no unread mark.
    @Test func searchResultsShowTheBanner() {
        #expect(Self.banner(Self.push(), on: .chatList, rows: ["!a"], showsSearchResults: true))
    }

    // MARK: Another chat, a thread, Settings

    @Test func anotherChatShowsTheBanner() {
        #expect(Self.system(Self.push(), active: [.chat(.room("!b"))]) == .app)
        #expect(Self.banner(Self.push(), on: .chat(.room("!b"))))
        #expect(Self.banner(Self.push(), on: .chat(.merged("m-seth"))))
    }

    @Test func settingsShowsTheBanner() {
        #expect(Self.system(Self.push(), active: [.settings]) == .app)
        #expect(Self.banner(Self.push(), on: .settings))
    }

    /// The thread covers its chat, so a message of the chat is not on
    /// screen. A message of the thread itself is.
    @Test func threadShowsTheBannerExceptForItsOwnMessages() {
        let thread = ForegroundScreen.thread(roomId: "!a", rootEventId: "$root")
        #expect(Self.banner(Self.push("!b"), on: thread))
        #expect(Self.banner(Self.push(), on: thread))
        #expect(Self.banner(Self.push(thread: "$other"), on: thread))
        #expect(!Self.banner(Self.push(thread: "$root"), on: thread))
    }

    // MARK: A quiet chat

    @Test(arguments: [ForegroundScreen.chatList, .chat(.room("!b")), .thread(roomId: "!b", rootEventId: "$r"), .settings])
    func quietChatHasNoBanner(screen: ForegroundScreen) {
        #expect(Self.system(Self.push(isQuiet: true), active: [screen]) == .app)
        #expect(!Self.banner(Self.push(isQuiet: true), on: screen))
    }

    // MARK: The system shows it

    @Test func noSceneMeansTheSystemShowsThePush() {
        #expect(Self.system(Self.push()) == .system)
    }

    @Test func reminderStaysWithTheSystem() {
        let reminder = ForegroundPush(target: NotificationTarget(roomId: "!a"), isReminder: true)
        #expect(Self.system(reminder, active: [.chat(.room("!a"))]) == .system)
        #expect(!Self.banner(reminder, on: .chat(.room("!b"))))
    }

    @Test func pushWithNoRoomStaysWithTheSystem() {
        #expect(Self.system(ForegroundPush(target: nil), active: [.settings]) == .system)
        #expect(!Self.banner(ForegroundPush(target: nil), on: .settings))
    }

    /// Notification Center covers the app: nobody sees an in-app banner.
    @Test func inactiveSceneLeavesThePushToTheSystem() {
        #expect(Self.system(Self.push(), inactive: [.chat(.room("!b"))]) == .system)
        #expect(Self.system(Self.push(), inactive: [.chatList]) == .system)
        #expect(Self.system(Self.push(), inactive: [.chat(.room("!a"))]) == .app)
        #expect(Self.system(Self.push(isQuiet: true), inactive: [.chatList]) == .systemListOnly)
    }
}
