import Core
import MatrixRustSDK
import Models
import OSLog
import SwiftUI
import UI

/// A merged chat on iOS (MATRIX-280): one timeline of every member room,
/// and a composer that sends to the right member. The iOS twin of the Mac
/// `MergedChatView`, over the same shared models.
///
/// - The timeline is the room timeline's container (`TimelineContainer`)
///   with a `MergedTimelineFeed` as its feed, and each row acts on its own
///   member room (`TimelineMemberRouting`).
/// - The composer is the room's `ComposerBar` with a `MergedComposerTarget`
///   over the shared `MergedComposerSession`, and the target chip.
/// - The title shows the merged chat's name, and under it each member
///   room's network and name (`MergedChatHeader`).
///
/// Presentation only (contract §11, 2026-11-10): every SDK call goes to one
/// member room through that room's `LiveTimeline`.
///
/// The screen follows the merged chat in the account data: a new name or
/// default room applies at once, and a new member list makes a new
/// `MergedLiveTimeline`, because a merged timeline's members are fixed.
struct MergedChatScreen: View {
    @Environment(AppState.self) private var appState

    /// The merged chat's ID.
    let mergeId: String
    let imageLoader: (any UI.ImageLoader)?

    var body: some View {
        if let client = appState.matrixClient, let merge = client.mergedChats?.document.merge(id: mergeId) {
            MergedChatSessionHost(client: client, merge: merge, imageLoader: imageLoader)
                .id(MergedChatMembers(id: merge.id, rooms: merge.rooms))
        } else {
            RoomDetailPlaceholder()
        }
    }
}

/// The identity of a merged chat's timeline: its ID and its member list.
private struct MergedChatMembers: Hashable {
    let id: String
    let rooms: [String]
}

/// Makes the merged timeline and the composer session once, when the view
/// appears, and keeps them for its life. A new member list gives the host a
/// new identity, so a new pair. Closing the chat releases both, and with
/// them the member timelines.
private struct MergedChatSessionHost: View {
    let client: MatrixClient
    let merge: MergedChat
    let imageLoader: (any UI.ImageLoader)?

    @State private var session: MergedComposerSession?

    var body: some View {
        Group {
            if let session {
                MergedChatContent(session: session, imageLoader: imageLoader)
            } else {
                Color(.systemBackground)
                    .navigationTitle(merge.name)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onAppear {
            guard session == nil else { return }
            Logger.roomList.info("opening merged chat \(merge.id, privacy: .public) with \(merge.rooms.count) member(s)")
            let timeline = MergedLiveTimeline(client: client, merge: merge)
            session = MergedComposerSession(timeline: timeline, merge: merge, client: client)
        }
        .onChange(of: merge) { _, newValue in
            session?.update(merge: newValue)
        }
    }
}

/// When the merged timeline marks its members as read.
private struct MergedChatReadKey: Equatable {
    let rowCount: Int
    let active: Bool
    let atBottom: Bool
}

/// The merged chat's timeline, composer, title, and thread screen.
private struct MergedChatContent: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.matrixLinkNavigator) private var linkNavigator

    let session: MergedComposerSession
    let imageLoader: (any UI.ImageLoader)?

    @State private var feed: MergedTimelineFeed?
    @State private var composerTarget: MergedComposerTarget?
    /// The thread screen pushed over the chat, with its member room.
    @State private var openThread: ThreadScreenRequest?
    /// Raised to put the keyboard focus in the composer.
    @State private var composerFocusRequest = 0

    private var timeline: MergedLiveTimeline {
        session.timeline
    }

    /// Each member room's label, then the rooms that did not load.
    private var subtitle: String {
        let labels = session.targetOptions.map { option in
            MergedSourceLabel(roomId: option.id, network: option.network, roomName: option.name.isEmpty ? nil : option.name)
        }
        return MergedChatHeader.subtitle(labels: labels, failedCount: timeline.failedRoomIds.count)
    }

    private var ownUserId: String {
        (try? appState.matrixClient?.userSession().userID) ?? ""
    }

    private var mediaLoader: (any TimelineMediaLoading)? {
        guard let client = appState.matrixClient?.client else { return nil }
        return LiveMediaLoader(client: client)
    }

    var body: some View {
        Group {
            if let feed, let composerTarget {
                ConversationLayout {
                    TimelineContainer(
                        feed: feed,
                        timeline: nil,
                        imageLoader: imageLoader,
                        ownUserId: ownUserId,
                        // A merged chat holds one person's direct chats.
                        showsReadReceipts: session.members.contains { $0.room.roomInfo?.isDirect == true },
                        media: mediaLoader,
                        ownAvatarUrl: appState.matrixClient?.ownAvatarUrl,
                        repliesInThreads: session.members.contains(where: \.repliesInThreads),
                        openThread: { openThread = $0 },
                        focusComposer: { composerFocusRequest += 1 },
                        client: appState.matrixClient,
                        memberRouting: TimelineMemberRouting(merged: timeline)
                    )
                } composer: {
                    ComposerBar(
                        target: composerTarget,
                        placeholder: ComposerPlaceholder.text(
                            isThreadTimeline: false,
                            mergedPlaceholder: session.placeholder,
                            roomName: nil
                        ),
                        focusRequest: composerFocusRequest,
                        mergedSession: session,
                        badgeImageLoader: imageLoader
                    )
                }
            } else {
                Color(.systemBackground)
            }
        }
        .navigationTitle(session.merge.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                MergedChatTitle(name: session.merge.name, subtitle: subtitle)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        .threadDestination($openThread) { request in
            // The thread of a merged row is in its own member room.
            if let member = request.roomId.flatMap(timeline.memberTimeline(for:)) {
                ThreadScreen(room: member.room, request: request, imageLoader: imageLoader)
            }
        }
        .onAppear {
            if feed?.timeline !== timeline {
                feed = MergedTimelineFeed(timeline: timeline)
                composerTarget = MergedComposerTarget(session: session, client: appState.matrixClient)
            }
            showLinkedEvent()
        }
        .onChange(of: linkNavigator?.pendingFocus) {
            showLinkedEvent()
        }
        .modifier(MergedChatLifecycle(session: session, scenePhase: scenePhase))
    }

    /// Shows the event of a Matrix link to a member room (MATRIX-257), with
    /// the room screen's steps (`LinkEventFocusSteps`), in that member.
    private func showLinkedEvent() {
        guard let linkNavigator else { return }
        for roomId in session.merge.rooms {
            guard let focus = linkNavigator.takeFocus(inRoom: roomId) else { continue }
            let steps = LinkEventFocusSteps(focus)
            timeline.focusEvent(.eventId(eventId: steps.roomEventId), inRoom: roomId)
            openThread = steps.thread.map { thread in
                var thread = thread
                thread.roomId = roomId
                return thread
            }
            return
        }
    }
}

/// The merged chat's work over its life, as the Mac `MergedChatView` does
/// it: the recent emoji, each member's own service image, the send target's
/// time rule, the read state, the time zone, and the close.
private struct MergedChatLifecycle: ViewModifier {
    @Environment(AppState.self) private var appState

    let session: MergedComposerSession
    let scenePhase: ScenePhase

    private var timeline: MergedLiveTimeline {
        session.timeline
    }

    func body(content: Content) -> some View {
        content
            // MATRIX-249, MATRIX-262: the quick reactions and the picker's
            // recent row.
            .task(priority: .utility) {
                await appState.matrixClient?.loadRecentEmojisIfNeeded()
            }
            // MATRIX-165: each member room draws the own image of its own
            // workspace.
            .task(priority: .utility) {
                for member in session.members {
                    appState.matrixClient?.loadOwnServiceAvatar(forRoom: member.room.id)
                }
            }
            // The send target moves to the default room 30 minutes after an
            // own last message, without any new activity.
            .task {
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(60))
                    } catch {
                        return
                    }
                    session.refresh()
                }
            }
            .modifier(OpenChatUnreadFlag(roomIDs: session.merge.rooms))
            // Read state: while the scene is active and the timeline shows
            // the newest rows, every member room is marked read, as on the
            // Mac.
            .task(
                id: MergedChatReadKey(rowCount: timeline.rows.count, active: scenePhase == .active, atBottom: timeline.isAtBottom),
                priority: .background
            ) {
                guard scenePhase == .active, timeline.isAtBottom else { return }
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                await timeline.markMembersAsRead(receiptType: .read)
            }
            // A new time zone moves the day boundaries of the merge.
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
                timeline.recomputeAll()
            }
            // MATRIX-330: a visit of each member room while the chat shows.
            .onAppear {
                timeline.startVisits()
            }
            .onDisappear {
                // As the room screen, this also runs under a pushed thread
                // screen.
                timeline.endVisits()
                session.stopTyping()
                let timeline = timeline
                Task {
                    Logger.roomList.info("leaving merged chat, marking its members as read")
                    await timeline.markMembersAsRead(receiptType: .fullyRead)
                }
            }
    }
}

/// The merged chat's title: its name, and under it each member room's
/// network and name. It sits in the navigation bar, which is the
/// navigation layer, so the bar keeps its glass.
struct MergedChatTitle: View {
    let name: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 0) {
            Text(name)
                .font(.headline)
                .lineLimit(1)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
