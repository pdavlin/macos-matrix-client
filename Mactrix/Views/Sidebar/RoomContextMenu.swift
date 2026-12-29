import Core
import MatrixRustSDK
import Models
import OSLog
import SwiftUI

struct RoomContextMenu: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) var windowState
    @Environment(\.openWindow) private var openWindow

    let room: SidebarRoom

    var body: some View {
        // MATRIX-116: a single-room window, or the room's open one brought
        // forward.
        Button {
            AnalyticsRecorder.noteContextCommand(.openInNewWindow)
            openWindow(value: RoomWindowID(roomId: room.id))
        } label: {
            Label("Open in New Window", systemImage: "macwindow.badge.plus")
        }

        Divider()

        if let roomInfo = room.roomInfo {
            // MATRIX-326: Mark as Read for a room that is unread for any
            // reason (a count or the flag): a main-thread receipt and the
            // flag cleared, as every Mark as Read of the app.
            let readChoice = RoomReadMenuChoice(roomInfo: roomInfo)
            Button {
                AnalyticsRecorder.noteContextCommand(readChoice == .markAsRead ? .markRead : .markUnread)
                switch readChoice {
                case .markAsRead:
                    // MATRIX-222: Mark as Read on the open chat opens the
                    // next chat.
                    SidebarInbox.openNextChat(ifOpenChatIn: [room.id], client: appState.matrixClient, windowState: windowState)
                    Task { await appState.matrixClient?.markAsRead(roomIds: [room.id], source: .menu) }
                case .markAsUnread:
                    AnalyticsRecorder.note(.readMark(roomID: AnalyticsID(room.id), action: .unread, source: .menu))
                    Task {
                        do {
                            Logger.viewCycle.info("marking room unread")
                            try await room.room.setUnreadFlag(newValue: true)
                        } catch {
                            Logger.viewCycle.error("failed to mark room unread: \(error)")
                        }
                    }
                }
            } label: {
                switch readChoice {
                case .markAsRead: Text("Mark as Read")
                case .markAsUnread: Text("Mark as Unread")
                }
            }

            Button {
                AnalyticsRecorder.noteContextCommand(roomInfo.isFavourite ? .unfavourite : .favourite)
                Task {
                    do {
                        Logger.viewCycle.info("mark room favourite: \(!roomInfo.isFavourite)")
                        try await room.room.setIsFavourite(isFavourite: !roomInfo.isFavourite, tagOrder: nil)
                    } catch {
                        Logger.viewCycle.error("failed to mark room favourite: \(error)")
                    }
                }

            } label: {
                if roomInfo.isFavourite {
                    Label("Unfavorite", systemImage: "heart.slash")
                } else {
                    Label("Favorite", systemImage: "heart")
                }
            }

            // MATRIX-272: the room's notification mode on the server, the
            // same call as the merged chat's Mute (MATRIX-141). MATRIX-273:
            // a Low Priority chat is always muted, so Unmute is off.
            let isUnmuteBlocked = roomInfo.isMuted && roomInfo.isLowPriority
            Button {
                AnalyticsRecorder.noteContextCommand(roomInfo.isMuted ? .unmute : .mute)
                SidebarMute.setMuted(
                    !roomInfo.isMuted,
                    roomIds: [room.id],
                    name: room.room.displayName() ?? "chat",
                    client: appState.matrixClient,
                    windowState: windowState
                )
            } label: {
                if roomInfo.isMuted {
                    Label("Unmute", systemImage: "bell")
                } else {
                    Label("Mute", systemImage: "bell.slash")
                }
            }
            .disabled(isUnmuteBlocked)
            .help(isUnmuteBlocked ? "Low Priority chats are always muted" : "")

            // MATRIX-273: the tag and the server mute change together, see
            // `LowPriorityMuteController`.
            Button {
                AnalyticsRecorder.noteContextCommand(roomInfo.isLowPriority ? .moveToInbox : .lowPriority)
                SidebarMute.setLowPriority(
                    !roomInfo.isLowPriority,
                    roomId: room.id,
                    name: room.room.displayName() ?? "chat",
                    client: appState.matrixClient,
                    windowState: windowState
                )
            } label: {
                // Beeper's Archive maps here (MATRIX-67): the low-priority tag
                // is the archive-like state the SDK exposes.
                if roomInfo.isLowPriority {
                    Label("Move to Inbox", systemImage: "tray.and.arrow.up")
                } else {
                    Label("Move to Low Priority", systemImage: "tray.and.arrow.down")
                }
            }

            AddToLabelMenu(roomId: room.id)

            // MATRIX-206, MATRIX-207.
            InboxMenuItems(roomIds: [room.id], name: room.room.displayName() ?? "chat")

            mergeButton(isDirect: roomInfo.isDirect)

            Button {
                AnalyticsRecorder.noteContextCommand(.copyLink)
                Task {
                    do {
                        let permalink = try await room.room.matrixToPermalink()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(permalink, forType: .string)
                        Logger.viewCycle.debug("copy room link: \(permalink)")
                    } catch {
                        Logger.viewCycle.error("unable to copy room link: \(error)")
                    }
                }
            } label: {
                Label("Copy Link", systemImage: "link")
            }
            .disabled(roomInfo.isDirect)
        }

        Button {
            AnalyticsRecorder.noteContextCommand(.leave)
            Task {
                do {
                    Logger.viewCycle.info("leaving room: \(room.room.id())")
                    try await room.room.leave()
                    // MATRIX-141 (orchestrator decision 2026-11-11): a room
                    // the user leaves here leaves its merged chat. There is
                    // no automatic prune of rooms left elsewhere.
                    appState.matrixClient?.mergedChats?.removeLeftRoom(room.id)
                    try await room.room.forget()

                    if windowState.selectedRoomId == room.room.id() {
                        windowState.selectedRoomId = nil
                    }
                } catch {
                    Logger.viewCycle.error("failed to leave room: \(error)")
                }
            }
        } label: {
            Label("Leave Room", systemImage: "minus.circle")
        }
    }

    /// "Merge with…" (MATRIX-141): opens the Merge Chats sheet with this
    /// chat. Only a one-to-one chat in no merged chat offers it (v1 limit).
    @ViewBuilder
    private func mergeButton(isDirect: Bool) -> some View {
        let mergedChats = appState.matrixClient?.mergedChats
        let document = mergedChats?.document ?? MergedChatDocument()
        if let mergedChats, RoomMergeStatus.of(roomId: room.id, isDirect: isDirect, document: document) == .mergeable {
            Button {
                AnalyticsRecorder.noteContextCommand(.merge)
                windowState.mergeEditor = .create(roomId: room.id)
            } label: {
                Label("Merge with…", systemImage: "rectangle.stack.badge.plus")
            }
            .disabled(!mergedChats.isEditable)
        }
    }
}
