/// What the iOS chat list shows, top to bottom (MATRIX-305, design C): the
/// invites, the favourites as the pinned grid, and every other chat in one
/// list by recency. Spaces stay out of the list: the drawer has them.
///
/// Each part keeps the order of the chats it gets, which is the SDK's
/// recency order. An invite is only in `invites`, so it stays at the top
/// while new messages move the other chats.
struct RoomListLayout<Item: RoomListItem> {
    let invites: [RoomListChat<Item>]
    let favourites: [RoomListChat<Item>]
    let list: [RoomListChat<Item>]

    @MainActor
    init(chats: [RoomListChat<Item>]) {
        var invites: [RoomListChat<Item>] = []
        var favourites: [RoomListChat<Item>] = []
        var list: [RoomListChat<Item>] = []
        for chat in chats where !chat.isSpace {
            if chat.isInvite {
                invites.append(chat)
            } else if chat.isFavourite {
                favourites.append(chat)
            } else {
                list.append(chat)
            }
        }
        self.invites = invites
        self.favourites = favourites
        self.list = list
    }

    var isEmpty: Bool {
        invites.isEmpty && favourites.isEmpty && list.isEmpty
    }

    /// The last chat on the screen (MATRIX-247): a room ID, or a merged
    /// chat's ID. When it shows, the user has seen every loaded room, and
    /// the list loads the next page.
    var lastChatID: String? {
        (list.last ?? favourites.last ?? invites.last)?.id
    }
}

/// The shape of the pinned grid.
enum RoomListGrid {
    /// The tiles in one row of the grid.
    static let columns = 4

    /// The favourites show as the grid at the standard text sizes. At the
    /// accessibility sizes a tile cannot hold a name, so they are the first
    /// rows of the list, with a star.
    static func showsGrid(isAccessibilitySize: Bool) -> Bool {
        !isAccessibilitySize
    }
}
