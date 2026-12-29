import Core
import MatrixRustSDK
import Models
import OSLog
import SwiftUI
import Tokens
import UI

struct TimelineGroupView: View {
    let timeline: LiveTimeline
    let timelineGroup: TimelineGroup

    var body: some View {
        switch timelineGroup {
        case .messages(let messages, _, _):
            ForEach(messages) { message in
                ChatMessageView(
                    timeline: timeline,
                    event: message.event,
                    msg: message.content,
                    grouping: Models.TimelineRowGrouping(isContinuation: message.id != messages.first?.id, gap: .none)
                )
            }
        case .stateChanges(let events, _, _):
            TimelineStateEventsView(timeline: timeline, events: events)
        case .virtual(let item, _, _):
            UI.VirtualItemView(item: item.asModel)
        }
    }
}

private struct TimelineReadKey: Equatable {
    let count: Int
    let active: Bool
}

struct ChatJoinedRoom: View {
    @Environment(AppState.self) private var appState
    @Environment(\.appearsActive) private var appearsActive
    @Bindable var timeline: LiveTimeline

    var room: LiveRoom {
        timeline.room
    }

    /// The thread panel (MATRIX-169) shows a thread-focused timeline.
    private var isThreadTimeline: Bool {
        timeline.focusedThreadId != nil
    }

    var toolbarSubtitle: String {
        guard let topic = room.room.topic() else { return "" }
        let firstLine = topic.split(whereSeparator: \.isNewline).first ?? ""
        return String(firstLine)
    }

    var body: some View {
        // MATRIX-198: the timeline runs under the floating glass composer.
        UI.TimelineComposerLayout(
            isAtBottom: timeline.isAtBottom,
            unseenCount: timeline.unseenArrivals,
            scrollToBottom: { timeline.requestScrollToBottom() },
            timeline: { bottomInset in
                TimelineViewRepresentable(timeline: timeline, items: timeline.timelineItems, bottomInset: bottomInset)
            },
            composer: {
                VStack(spacing: 8) {
                    // MATRIX-173: a reply to a thread that was not sent.
                    ThreadReplyNoticeBar(timeline: timeline)
                    ChatInputView(room: room.room, timeline: timeline, replyTo: $timeline.sendReplyTo)
                }
            }
        )
        // Delete confirmation and forward sheets (MATRIX-110, MATRIX-112).
        .timelineActionSheets(timeline: timeline)
        .background(Color(NSColor.controlBackgroundColor))
        .navigationTitle(room.room.displayName() ?? "Unknown room")
        .navigationSubtitle(toolbarSubtitle)
        .frame(minWidth: 250, minHeight: 200)
        // MATRIX-111: the hover row's quick reactions are the recent
        // emoji. One SDK read per session; later rooms return at once.
        .task {
            await appState.matrixClient?.loadRecentEmojisIfNeeded()
        }
        .task(priority: .background) {
            do {
                try await Task.sleep(for: .seconds(2))
                try await appState.matrixClient?.client?.trackRecentlyVisitedRoom(room: timeline.room.id)
                Logger.viewCycle.debug("marked room as recently visited: \(timeline.room.id)")
            } catch is CancellationError {
                /* sleep cancelled */
            } catch {
                Logger.viewCycle.error("failed to mark room as recently visited: \(error)")
            }
        }
        // MATRIX-265: the thread panel sends a threaded `.read` and leaves
        // the room's fully-read marker alone (`TimelineReadReceiptRule`).
        .task(id: TimelineReadKey(count: timeline.timelineItems.count, active: appearsActive), priority: .background) {
            guard appearsActive,
                  Models.TimelineReadReceiptRule.sendsReadReceipt(isThreadTimeline: isThreadTimeline) else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                Logger.viewCycle.debug("Mark room as read")
                try await timeline.timeline?.markAsRead(receiptType: .read)
                // MATRIX-330: once a visit.
                timeline.noteReadOnOpen()
            } catch is CancellationError {
                /* sleep cancelled */
            } catch {
                Logger.viewCycle.error("failed to send timeline read receipt: \(error)")
            }
        }
        .onDisappear {
            // MATRIX-330: the room went away, also with its window. A thread
            // timeline has no visit.
            timeline.endVisit()
            guard Models.TimelineReadReceiptRule.sendsFullyReadMarker(isThreadTimeline: isThreadTimeline) else { return }
            Task {
                guard let timeline = timeline.timeline else { return }
                do {
                    Logger.viewCycle.info("Unfocusing room, marking it as read")
                    try await timeline.markAsRead(receiptType: .fullyRead)
                } catch {
                    Logger.viewCycle.error("Failed to mark room as read: \(error)")
                }
            }
        }
    }
}

struct ChatView: View {
    @Bindable var timeline: LiveTimeline

    var room: LiveRoom {
        timeline.room
    }

    init(timeline: LiveTimeline) {
        self.timeline = timeline
    }

    @ViewBuilder
    var invitedRoom: some View {
        Text("Invited to room")
            .font(.title)

        Button("Accept Invite") {
            Task {
                do {
                    try await room.room.join()
                } catch {
                    Logger.viewCycle.error("failed to join: \(error)")
                }
            }
        }

        Button("Reject Invite") {
            Task {
                do {
                    try await room.room.leave()
                    try await room.room.forget()
                } catch {
                    Logger.viewCycle.error("failed to leave room: \(error)")
                }
            }
        }
    }

    var body: some View {
        switch room.room.membership() {
        case .joined:
            ChatJoinedRoom(timeline: timeline)
        case .invited:
            invitedRoom
        case .left:
            Text("You have left this room")
        case .knocked:
            Text("You have knocked to ask to join this room")
        case .banned:
            Text("You are banned from this room")
        }
    }
}
