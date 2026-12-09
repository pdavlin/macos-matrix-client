@testable import MactrixiOS
import Models
import SnapshotTesting
import SwiftUI
import UIKit
import XCTest

/// MATRIX-278: the chat list's avatars follow the Mac's rule
/// (`UI.ChatListAvatar`): a room avatar's image placeholder (no loader, so
/// the initials behind the image show), a DM's hero, a group's bubble
/// cluster, plain initials, and a merged chat of DMs, in light and dark.
///
/// The references hold for one simulator runtime and device
/// (`SnapshotRuntime`, in `ThreadSnapshotTests.swift`); another runtime, as
/// on CI, skips these tests. To record again: delete
/// `__Snapshots__/RoomListAvatarSnapshotTests`, run the tests one time
/// (they record and fail), then run them again.
@MainActor
final class RoomListAvatarSnapshotTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(SnapshotRuntime.matchesReferences, SnapshotRuntime.skipReason)
    }

    func testAvatarsLight() {
        assertSnapshot(of: shell(), as: image(.light), named: "light")
    }

    func testAvatarsDark() {
        assertSnapshot(of: shell(), as: image(.dark), named: "dark")
    }

    // MARK: - Views

    private static let ana = ChatListHero(userId: "@ana:example.org", displayName: "Ana Lima")
    private static let ben = ChatListHero(userId: "@ben:example.org", displayName: "Ben Ode")
    private static let cy = ChatListHero(userId: "@cy:example.org", displayName: "Cy Park")
    private static let justin = ChatListHero(
        userId: "@justin:example.org",
        displayName: "Justin Hale",
        avatarUrl: "mxc://example.org/justin"
    )

    private static let rooms: [Item] = [
        .init(id: "!photo", title: "Climbing crew", avatarUrl: "mxc://example.org/climbing", heroes: [ana, ben, cy]),
        .init(id: "!group", title: "#eng-platform (Slack)", heroes: [ana, ben, cy]),
        .init(id: "!solo", title: "Neighborhood"),
        .init(id: "!justin-wa", title: "Justin (WhatsApp)", isDirect: true, heroes: [justin]),
        .init(id: "!justin-signal", title: "Justin (Signal)", isDirect: true, heroes: [justin]),
        .init(id: "!sam", title: "Sam (WhatsApp)", isDirect: true),
    ]

    private static let merges = MergedChatDocument(merges: [
        MergedChat(id: "merged-justin", name: "Justin", rooms: ["!justin-wa", "!justin-signal"]),
    ])

    private func shell() -> some View {
        RoomNavigationShell(
            rooms: Self.rooms,
            chats: Item.chats(Self.rooms, merges: Self.merges),
            isLoading: false,
            imageLoader: nil,
            usesStack: true
        ) { _ in
            EmptyView()
        }
        .frame(width: 390, height: 500)
    }

    /// A fixed light or dark appearance, so the image does not follow the
    /// simulator's.
    private func image<Content: View>(_ style: UIUserInterfaceStyle) -> Snapshotting<Content, UIImage> {
        .image(layout: .sizeThatFits, traits: UITraitCollection(userInterfaceStyle: style))
    }
}
