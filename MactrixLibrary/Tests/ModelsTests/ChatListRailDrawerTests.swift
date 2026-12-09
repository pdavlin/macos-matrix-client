import Foundation
@testable import Models
import Testing

/// MATRIX-277: the iPhone rail drawer's state, its stored selection, and the
/// list title with a rail selection.
struct ChatListRailDrawerTests {
    private let width = 300.0

    // MARK: Open and close

    @Test
    func theDrawerStartsClosed() {
        let drawer = ChatListRailDrawer()

        #expect(!drawer.isOpen)
        #expect(drawer.progress == 0)
        #expect(!drawer.isShown)
    }

    @Test
    func openAndCloseSettleAtOnce() {
        var drawer = ChatListRailDrawer()

        drawer.open()
        #expect(drawer.isOpen)
        #expect(drawer.progress == 1)

        drawer.close()
        #expect(!drawer.isOpen)
        #expect(drawer.progress == 0)
    }

    // MARK: Edge swipe from closed

    @Test
    func theDrawerFollowsTheFingerFromClosed() {
        var drawer = ChatListRailDrawer()

        drawer.drag(translation: 75, width: width)

        #expect(drawer.progress == 0.25)
        #expect(drawer.isShown)
        #expect(!drawer.isOpen)
    }

    @Test
    func theDragStopsAtTheDrawersEdges() {
        var drawer = ChatListRailDrawer()

        drawer.drag(translation: 900, width: width)
        #expect(drawer.progress == 1)

        drawer.drag(translation: -40, width: width)
        #expect(drawer.progress == 0)
    }

    @Test
    func aSlowDragPastHalfSettlesOpen() {
        var drawer = ChatListRailDrawer()

        drawer.endDrag(translation: 160, velocity: 100, width: width)

        #expect(drawer.isOpen)
        #expect(drawer.dragProgress == nil)
    }

    @Test
    func aSlowShortDragSettlesClosed() {
        var drawer = ChatListRailDrawer()

        drawer.endDrag(translation: 100, velocity: 100, width: width)

        #expect(!drawer.isOpen)
        #expect(drawer.progress == 0)
    }

    @Test
    func aFlickOpensFromAShortDrag() {
        var drawer = ChatListRailDrawer()

        drawer.endDrag(translation: 40, velocity: 900, width: width)

        #expect(drawer.isOpen)
    }

    @Test
    func aCancelledDragGoesBack() {
        var drawer = ChatListRailDrawer()
        drawer.drag(translation: 200, width: width)

        drawer.cancelDrag()

        #expect(!drawer.isOpen)
        #expect(drawer.progress == 0)
    }

    // MARK: Swipe to close

    @Test
    func theDrawerFollowsTheFingerFromOpen() {
        var drawer = ChatListRailDrawer(isOpen: true)

        drawer.drag(translation: -150, width: width)

        #expect(drawer.progress == 0.5)
    }

    @Test
    func aFlickToTheLeadingSideCloses() {
        var drawer = ChatListRailDrawer(isOpen: true)

        drawer.endDrag(translation: -30, velocity: -800, width: width)

        #expect(!drawer.isOpen)
    }

    @Test
    func aSlowShortDragFromOpenStaysOpen() {
        var drawer = ChatListRailDrawer(isOpen: true)

        drawer.endDrag(translation: -60, velocity: -50, width: width)

        #expect(drawer.isOpen)
    }

    @Test
    func onlyAHorizontalMoveToTheLeadingSideCloses() {
        #expect(ChatListRailDrawer.isClosingDrag(horizontal: -40, vertical: 10))
        #expect(!ChatListRailDrawer.isClosingDrag(horizontal: -10, vertical: 40))
        #expect(!ChatListRailDrawer.isClosingDrag(horizontal: 40, vertical: 0))
    }

    // MARK: Width

    @Test
    func theDrawerTakesMostOfANarrowScreenUpToItsMaximum() {
        #expect(abs(ChatListRailDrawer.width(forScreenWidth: 300) - 246) < 0.001)
        #expect(ChatListRailDrawer.width(forScreenWidth: 402) == 320)
        #expect(ChatListRailDrawer.width(forScreenWidth: 0) == 0)
    }

    // MARK: Stored selection

    @Test
    func theSelectionRoundTripsThroughItsStoredText() {
        for filter in [ChatListRailFilter.inbox, .space("!s:example.org"), .label("work")] {
            #expect(ChatListRailFilter(storageValue: filter.storageValue) == filter)
        }
    }

    @Test
    func aRoomIdWithAColonKeepsItsColon() {
        #expect(ChatListRailFilter(storageValue: "space:!abc:example.org") == .space("!abc:example.org"))
    }

    @Test
    func unreadableTextRestoresTheInbox() {
        #expect(ChatListRailFilter(storageValue: nil) == .inbox)
        #expect(ChatListRailFilter(storageValue: "") == .inbox)
        #expect(ChatListRailFilter(storageValue: "space:") == .inbox)
        #expect(ChatListRailFilter(storageValue: "folder:x") == .inbox)
    }

    // MARK: Title

    @Test
    func theTitleNamesTheRailItemAndTheListFilter() {
        #expect(ChatListFilter.inbox.iosListTitle(railName: nil) == "Chats")
        #expect(ChatListFilter.lowPriority.iosListTitle(railName: nil) == ChatListFilter.lowPriority.title)
        #expect(ChatListFilter.inbox.iosListTitle(railName: "Work") == "Work")
        #expect(ChatListFilter.archived.iosListTitle(railName: "Work") == "Work · \(ChatListFilter.archived.title)")
    }
}
