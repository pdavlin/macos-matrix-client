import MatrixRustSDK
import Models

// MATRIX-310: what a test of the Mac sidebar sets on a client with no
// server: its room list and its unread tracker. The app's test target
// imports Core with `@_spi(Testing) import Core`. Its Test configuration
// builds Core with no testability, so `@testable` is not available there.

@_spi(Testing) public extension MatrixClient {
    /// Opens `entries` as the client's room list, with one page.
    func useRoomList(_ entries: RoomListEntriesWithDynamicAdaptersResult) {
        let subscription = RoomListSubscription(entries)
        roomListSubscription = subscription
        roomListPager = RoomListPager(controller: subscription.controller)
    }

    /// The SDK reported its count of the rooms (`RoomList.loadingState`).
    func noteRoomListLoadingState(_ state: RoomListLoadingState) {
        roomListPager?.noteLoadingState(state)
    }

    /// The room list reported `running` (`applyRoomListState(_:)`).
    func noteRoomListRan() {
        roomListHasRun = true
    }
}

@_spi(Testing) public extension UnreadChatsTracker {
    /// Replaces the state of each room.
    func replaceChats(_ chats: [String: UnreadChatState]) {
        self.chats = chats
    }
}
