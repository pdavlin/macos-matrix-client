#if DEBUG
    import Foundation
    import Models

    /// The sample chats of `-RoomListFixture` (MATRIX-305): invented people,
    /// no account, with the previews, times, networks, and states that a row
    /// of the chat list can show. The newest chat is first.
    ///
    /// A bridged direct chat keeps its "(WhatsApp)" name ending, as the
    /// bridges set it.
    @MainActor
    enum RoomListFixtureRooms {
        private typealias Item = SampleRoomListItem

        /// The chats that the launch arguments pick.
        static var launched: [SampleRoomListItem] {
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-RoomListFixtureLarge") { return large }
            return arguments.contains("-RoomListFixtureInvite") ? withInvite : standard
        }

        /// The chats, with the two members of `merges` in them.
        static let standard: [SampleRoomListItem] = [
            direct(
                "!nora", "Nora Lindqvist", .signal, "9:38 AM",
                "Landed! I am on the 10:05 train, so I should be home before lunch"
            ) {
                $0.isFavourite = true
                $0.unreadMessages = 2
            },
            direct(
                "!maya", "Maya Okafor", .whatsApp, "9:34 AM",
                "I moved dinner to Friday because they had no table for six on Thursday. Does 7:30 still work for you two?"
            ) {
                $0.unreadMessages = 1
            },
            group("!oncall", "#platform-oncall", .slack, "9:33 AM", "Ines: Restarted the worker, the queue is draining"),
            group(
                "!review", "#design-review", .slack, "9:26 AM",
                "Owen: Can you look at the new empty state before the 11:00 review? The second screen is the one that changed"
            ) {
                $0.unreadMessages = 4
                $0.unreadMentions = 1
            },
            group(
                "!family", "Family", .whatsApp, "9:21 AM", "Theo: Who took the good umbrella?",
                ["Theo Brandt", "Lena Brandt", "Ruth Brandt"]
            ) {
                $0.isFavourite = true
            },
            direct("!elena", "Elena Voss", .signal, "9:12 AM", "You: Thanks, these are great. One more thing about the budget") {
                $0.hasSendFailure = true
            },
            direct("!priya-wa", "Priya Raman", .whatsApp, "8:57 AM", "You: Perfect, I will bring the projector") {
                $0.isFavourite = true
            },
            group(
                "!street", "Maple Street neighbors", .whatsApp, "8:48 AM",
                "Carla: Lost cat near the station, gray with a white chest. Please check your garages"
            ) {
                $0.unreadMessages = 40
                $0.isMuted = true
            },
            direct("!tomas", "Tomás Rivera", .googleChat, "8:31 AM", "You: Shipped. The dashboard updates in about an hour"),
            direct("!priya-slack", "Priya Raman", .slack, "Yesterday", "The deck is in the folder"),
            direct("!sam", "Sam Whitaker", .whatsApp, "Yesterday", "Photo") { $0.isMarkedUnread = true },
            group(
                "!books", "Book club", nil, "Yesterday",
                "Hana: Chapter 12 for next week. It is a long one, so start early and bring snacks"
            ),
            group("!soccer", "Soccer parents", .groupMe, "Yesterday", "Dale: Saturday moved to the north field at 10:15"),
            group("!release", "#release-notes", .slack, "Mon", "Ines: 4.2 is out. The thread has the list of fixes"),
            direct("!grace", "Grace Adeyemi", .whatsApp, "Sun", "See you in the new year, safe travels"),
            group(
                "!trail", "Trail run Sunday", .signal, "Sat", "Felix: 14 km with two water stops. Meet at the lower car park",
                ["Felix Aronsen", "June Park", "Omar Said"]
            ),
            group("!climb", "Climbing crew", .groupMe, "12/2/26", "Jonas: Photo") { $0.isFavourite = true },
            direct("!ingrid", "Ingrid Halloran", .googleMessages, "11/24/26", "You: Thank you, same time next term"),
        ]

        /// `standard` and an invite, for `-RoomListFixtureInvite`.
        static let withInvite: [SampleRoomListItem] = standard + [
            group("!invite", "Garden committee", nil, "9:02 AM", "Invited you") { $0.isInvite = true },
        ]

        /// One person on two networks, merged on the Mac.
        static let merges = MergedChatDocument(merges: [
            MergedChat(id: "merged-priya", name: "Priya Raman", rooms: ["!priya-wa", "!priya-slack"]),
        ])

        /// 300 chats with 8 favourites, for `-RoomListFixtureLarge`.
        static let large: [SampleRoomListItem] = (0 ..< 300).map { index in
            let chat = standard[index % standard.count]
            var item = chat.copy(id: "!large\(index)", title: "\(index) \(chat.title)")
            item.isFavourite = index < 8
            return item
        }

        private static func direct(
            _ id: String,
            _ name: String,
            _ network: ChatListNetwork?,
            _ time: String,
            _ preview: String,
            _ change: (inout SampleRoomListItem) -> Void = { _ in }
        ) -> SampleRoomListItem {
            let title = switch network {
            case .signal, .whatsApp: "\(name) (\(network?.displayName ?? ""))"
            default: name
            }
            let hero = ChatListHero(userId: "@\(id.dropFirst()):example.org", displayName: name)
            var item = Item(id: id, title: title, isDirect: true, heroes: [hero])
            item.preview = preview
            item.timestamp = time
            item.network = network
            change(&item)
            return item
        }

        private static func group(
            _ id: String,
            _ title: String,
            _ network: ChatListNetwork?,
            _ time: String,
            _ preview: String,
            _ members: [String] = [],
            _ change: (inout SampleRoomListItem) -> Void = { _ in }
        ) -> SampleRoomListItem {
            var item = Item(id: id, title: title, heroes: members.map { ChatListHero(userId: "@\($0):example.org", displayName: $0) })
            item.preview = preview
            item.timestamp = time
            item.network = network
            change(&item)
            return item
        }
    }

    private extension SampleRoomListItem {
        func copy(id: String, title: String) -> SampleRoomListItem {
            var item = SampleRoomListItem(
                id: id, title: title, isDirect: isDirect, isMuted: isMuted,
                unreadMessages: unreadMessages, unreadMentions: unreadMentions, heroes: heroes
            )
            item.preview = preview
            item.timestamp = timestamp
            item.network = network
            return item
        }
    }
#endif
