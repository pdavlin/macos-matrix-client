import AppKit
import Models
import SwiftUI
import Testing
@testable import UI

/// MATRIX-321: "Mark 12 Chats as Read" in the menu of each rail item.
@MainActor
struct LabelRailMenuTests {
    private static let space = ChatListRailSpace(id: "!acme", name: "Acme")
    private static let label = ChatLabel(id: "work", name: "Work")

    private static func group(_ count: Int) -> ChatListUnreadGroup {
        ChatListUnreadGroup(items: (0 ..< count).map { index in
            .room(ChatListEntry(
                row: ChatListRowModel(id: "!\(index)", title: "", unread: ChatListUnread(count: 1, isUnread: true))
            ))
        })
    }

    /// The menu of each rail item, from the top, as a right click gets it.
    private func menus(isEditable: Bool = true, actions: LabelRailActions) throws -> [NSMenu] {
        let rail = LabelRail(spaces: [Self.space], labels: [Self.label], selection: .inbox, isEditable: isEditable, actions: actions)
        let view = NSHostingView(rootView: rail)
        view.frame = CGRect(x: 0, y: 0, width: 60, height: 400)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        var found: [NSMenu] = []
        for y in stride(from: 395.0, to: 0, by: -10) {
            let point = CGPoint(x: 30, y: y)
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            let views = view.hitTest(point).map { Array(sequence(first: $0, next: \.superview)) } ?? []
            guard let menu = views.lazy.compactMap({ $0.menu(for: event) }).first,
                  menu.items.map(\.title) != found.last?.items.map(\.title)
            else { continue }
            menu.update()
            found.append(menu)
        }
        return found
    }

    private static func titles(_ menu: NSMenu) -> [String] {
        menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    }

    @Test
    func eachItemMarksItsOwnChats() throws {
        func group(_ item: ChatListRailFilter) -> ChatListUnreadGroup {
            switch item {
            case .inbox: Self.group(12)
            case .space: Self.group(1)
            case .label: Self.group(3)
            }
        }
        var marked: [ChatListUnreadGroup] = []
        var actions = LabelRailActions.none
        actions.unread = group
        actions.markAsRead = { marked.append($0) }

        let menus = try menus(actions: actions)

        #expect(menus.map(Self.titles) == [
            ["Mark 12 Chats as Read"],
            ["Mark 1 Chat as Read", "Browse Rooms…"],
            ["Mark 3 Chats as Read", "Edit Label…", "Mute Label", "Show in Inbox", "Delete Label…"],
        ])
        menus.forEach { $0.performActionForItem(at: 0) }
        #expect(marked == [group(.inbox), group(.space("!acme")), group(.label("work"))])
    }

    @Test
    func withNoUnreadChatTheItemIsDimmed() throws {
        let menus = try menus(actions: .none)
        #expect(menus.map { $0.items[0].title } == Array(repeating: "Mark Chats as Read", count: 3))
        #expect(menus.allSatisfy { !$0.items[0].isEnabled })
    }

    /// Labels that cannot be written turn off only the items that write them.
    @Test
    func theItemDoesNotNeedWritableLabels() throws {
        var actions = LabelRailActions.none
        actions.unread = { _ in Self.group(2) }
        let label = try #require(try menus(isEditable: false, actions: actions).last)
        #expect(label.items.filter(\.isEnabled).map(\.title) == ["Mark 2 Chats as Read"])
    }
}
