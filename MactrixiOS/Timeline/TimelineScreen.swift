import Core
import MatrixRustSDK
import Models
import OSLog
import SwiftUI
import Tokens
import UI
import UIKit

/// The iOS timeline for one joined room (MATRIX-85). The single entry point
/// the room list's detail opens, through `LiveRoomScreen` (MATRIX-102).
///
/// It owns the room's `LiveTimeline`, created once on first appearance: a
/// timeline configures an SDK timeline when it is created, so it must not be
/// created again on every view init.
///
/// A thread chip or "Reply in Thread" pushes the thread screen over it
/// (MATRIX-245, `ThreadScreen`).
struct TimelineScreen: View {
    /// MATRIX-257: the event a Matrix link asks this room to show.
    @Environment(\.matrixLinkNavigator) private var linkNavigator

    let room: LiveRoom
    let imageLoader: (any UI.ImageLoader)?

    @State private var timeline: LiveTimeline?
    /// The thread screen pushed over the room, or nil (MATRIX-245).
    @State private var openThread: ThreadScreenRequest?

    init(room: LiveRoom, imageLoader: (any UI.ImageLoader)? = nil) {
        self.room = room
        self.imageLoader = imageLoader
    }

    var body: some View {
        Group {
            if let timeline {
                LiveTimelineContainer(timeline: timeline, imageLoader: imageLoader) { request in
                    openThread = request
                }
            } else {
                Color(.systemBackground)
            }
        }
        .navigationTitle(room.displayName ?? "Room")
        .navigationBarTitleDisplayMode(.inline)
        .threadDestination($openThread) { request in
            ThreadScreen(room: room, request: request, imageLoader: imageLoader)
        }
        .onAppear {
            if timeline?.room.id != room.id {
                // MATRIX-330: a room that goes away ends its visit.
                timeline?.endVisit()
                timeline = LiveTimeline(room: room)
            }
            // MATRIX-330: a list tap when nothing else asked. A return from
            // a pushed thread screen keeps the visit.
            timeline?.startVisit(source: RoomOpenSourceHints.take(for: room.id) ?? .sidebar)
            showLinkedEvent()
        }
        .onDisappear {
            // The screen also disappears under a pushed thread screen.
            if openThread == nil {
                timeline?.endVisit()
            }
        }
        .onChange(of: linkNavigator?.pendingFocus) {
            showLinkedEvent()
        }
    }

    /// Shows the event of a Matrix link to this room (MATRIX-257), with the
    /// Mac's steps (`LinkEventFocusSteps`). An event that the timeline has
    /// not loaded stays a pending scroll (`LiveTimeline.focusEvent(id:)`).
    private func showLinkedEvent() {
        guard let timeline, let focus = linkNavigator?.takeFocus(inRoom: room.id) else { return }
        let steps = LinkEventFocusSteps(focus)
        timeline.focusEvent(id: .eventId(eventId: steps.roomEventId))
        openThread = steps.thread
    }
}

/// The container for a live timeline, plus the read receipts the Mac
/// `ChatJoinedRoom` sends. The room screen and the thread screen
/// (MATRIX-245) both show one.
///
/// Only a room timeline sends read receipts. The thread screen sends none
/// until MATRIX-260. The Mac thread panel sends a threaded `.read` and no
/// `.fullyRead` (MATRIX-265, `TimelineReadReceiptRule`).
struct LiveTimelineContainer: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase

    let timeline: LiveTimeline
    let imageLoader: (any UI.ImageLoader)?
    /// Pushes the thread screen (MATRIX-245). The thread screen gives none:
    /// its root draws no chip, and its "Reply in Thread" replies in place.
    let openThread: @MainActor (ThreadScreenRequest) -> Void

    @State private var feed: LiveTimelineFeed?
    @State private var composerTarget: LiveComposerTarget?
    /// Raised to put the keyboard focus in the composer (`ComposerBar`).
    @State private var composerFocusRequest: Int

    /// - Parameters:
    ///   - focusesComposer: true when the composer takes the keyboard focus
    ///     at open: a thread screen opened by "Reply in Thread".
    init(
        timeline: LiveTimeline,
        imageLoader: (any UI.ImageLoader)?,
        focusesComposer: Bool = false,
        openThread: @escaping @MainActor (ThreadScreenRequest) -> Void = { _ in }
    ) {
        self.timeline = timeline
        self.imageLoader = imageLoader
        self.openThread = openThread
        _composerFocusRequest = State(initialValue: focusesComposer ? 1 : 0)
    }

    private var isRoomTimeline: Bool {
        timeline.focusedThreadId == nil
    }

    private var ownUserId: String {
        (try? appState.matrixClient?.userSession().userID) ?? ""
    }

    private var mediaLoader: (any TimelineMediaLoading)? {
        // `client` is nil until a session is restored, and again after sign out.
        guard let client = appState.matrixClient?.client else { return nil }
        return LiveMediaLoader(client: client)
    }

    var body: some View {
        Group {
            if let feed, let composerTarget {
                ConversationLayout {
                    TimelineContainer(
                        feed: feed,
                        timeline: timeline,
                        imageLoader: imageLoader,
                        ownUserId: ownUserId,
                        showsReadReceipts: timeline.room.roomInfo?.isDirect == true,
                        media: mediaLoader,
                        ownAvatarUrl: appState.matrixClient?.ownAvatarUrl,
                        repliesInThreads: timeline.repliesInThreads,
                        openThread: openThread,
                        focusComposer: { composerFocusRequest += 1 },
                        client: appState.matrixClient
                    )
                } composer: {
                    ComposerBar(
                        target: composerTarget,
                        placeholder: ComposerPlaceholder.text(
                            isThreadTimeline: !isRoomTimeline,
                            mergedPlaceholder: nil,
                            roomName: timeline.room.displayName
                        ),
                        focusRequest: composerFocusRequest
                    )
                    // A new room starts with an empty field.
                    .id(ObjectIdentifier(composerTarget))
                }
            } else {
                Color(.systemBackground)
            }
        }
        .onAppear {
            if feed?.timeline !== timeline {
                feed = LiveTimelineFeed(timeline: timeline)
                composerTarget = LiveComposerTarget(timeline: timeline, client: appState.matrixClient)
            }
        }
        // The account's recent emoji rank the quick reactions (MATRIX-262)
        // and fill the picker's recent row (MATRIX-249), as on the Mac. A
        // no-op once the list has loaded in this session.
        .task(priority: .utility) {
            await appState.matrixClient?.loadRecentEmojisIfNeeded()
        }
        // MATRIX-165, MATRIX-254: the own Slack image of the room's
        // workspace, for own messages. A chat open is the trigger, as on the
        // Mac; the store reads only when its answer is absent or old.
        .task(id: timeline.room.id, priority: .utility) {
            appState.matrixClient?.loadOwnServiceAvatar(forRoom: timeline.room.id)
        }
        .modifier(OpenChatUnreadFlag(roomIDs: isRoomTimeline ? [timeline.room.id] : []))
        .task(id: ReadKey(count: timeline.timelineItems.count, active: scenePhase == .active), priority: .background) {
            guard isRoomTimeline, scenePhase == .active else { return }
            do {
                try await Task.sleep(for: .seconds(1))
                try await timeline.timeline?.markAsRead(receiptType: .read)
                // MATRIX-330: once a visit.
                timeline.noteReadOnOpen()
            } catch is CancellationError {
                /* sleep cancelled */
            } catch {
                Logger.timelineIOS.error("failed to send timeline read receipt: \(error)")
            }
        }
        .onDisappear {
            // The room screen also disappears under a pushed thread screen
            // (MATRIX-245), as it does when the room closes.
            guard isRoomTimeline else { return }
            Task {
                do {
                    try await timeline.timeline?.markAsRead(receiptType: .fullyRead)
                } catch {
                    Logger.timelineIOS.error("failed to mark room as read: \(error)")
                }
            }
        }
    }

    private struct ReadKey: Equatable {
        let count: Int
        let active: Bool
    }
}

/// The scroll container with its floating scroll-to-bottom chip. Feed-generic,
/// so the DEBUG fixture shows the same container a live room does.
struct TimelineContainer: View {
    let feed: TimelineFeed
    let timeline: LiveTimeline?
    let imageLoader: (any UI.ImageLoader)?
    let ownUserId: String
    /// D-3: receipts render in direct rooms only.
    let showsReadReceipts: Bool
    var media: (any TimelineMediaLoading)?
    var fallbackActions: (any TimelineFallbackRowActions)?
    /// The account's global profile avatar (MATRIX-163).
    var ownAvatarUrl: String?
    /// Thread entry points (MATRIX-245, MATRIX-246): see `TimelineRowContext`.
    var repliesInThreads = false
    var openThread: @MainActor (ThreadScreenRequest) -> Void = { _ in }
    var focusComposer: @MainActor () -> Void = {}
    /// Reactions (MATRIX-249): see `TimelineRowContext`.
    var client: MatrixClient?
    /// A merged chat's member timelines (MATRIX-280): each row acts on its
    /// own member room. Nil for one room, whose rows act on `timeline`.
    var memberRouting: TimelineMemberRouting?

    /// The file the full-screen viewer shows. Presented from here, not from
    /// a cell: a cell is recycled or reconfigured at any update.
    @State private var viewerItem: MediaViewerItem?
    /// The message the reaction picker sheet reacts to (MATRIX-249), from
    /// here for the same reason.
    @State private var reactionPicker: TimelineReactionPickerRequest?

    @AppStorage(TypographyToken.fontSizeStorageKey) private var fontSize = TypographyToken.defaultBaseFontSize
    /// MATRIX-257: the shell's link action, handed to the cells.
    @Environment(\.openURL) private var openURL

    private var typography: TimelineTypography {
        TimelineTypography(base: CGFloat(fontSize))
    }

    private var rowContext: TimelineRowContext {
        TimelineRowContext(
            timeline: timeline,
            imageLoader: imageLoader,
            ownUserId: ownUserId,
            showsReadReceipts: showsReadReceipts,
            typography: typography,
            retryPagination: { [feed] in feed.retryPagination() },
            media: media,
            openMedia: { viewerItem = $0 },
            fallbackActions: fallbackActions,
            ownAvatarUrl: ownAvatarUrl,
            repliesInThreads: repliesInThreads,
            openThread: openThread,
            focusComposer: focusComposer,
            client: client,
            openReactionPicker: { reactionPicker = $0 },
            ownServiceAvatarUrl: TimelineRowContext.ownServiceAvatarLookup(client: client, roomId: timeline?.room.id),
            isBookmarked: TimelineRowContext.bookmarkLookup(client: client, roomId: timeline?.room.id),
            openURL: openURL,
            memberRouting: memberRouting
        )
    }

    var body: some View {
        // MATRIX-301: the composer is in the bottom safe area
        // (`ConversationLayout`), over the home indicator or the keyboard.
        // The timeline goes under all of it, and takes it as an inset.
        GeometryReader { proxy in
            TimelineCollectionRepresentable(
                feed: feed,
                rowContext: rowContext,
                bottomInset: TimelineComposerInset.bottomInset(coveredHeight: proxy.safeAreaInsets.bottom)
            )
            .ignoresSafeArea(edges: .bottom)
        }
        // In the safe area, so the chip stays above the composer.
        .overlay(alignment: .bottomTrailing) {
            if !feed.isAtBottom {
                // A phone in landscape with the keyboard and a reply can have
                // no space for the chip. Then it does not show: it would be on
                // the navigation bar.
                ViewThatFits(in: .vertical) {
                    // An opaque control, not glass: it floats over the timeline,
                    // and the glass rule keeps glass off scrollable content.
                    UI.ScrollToBottomChip(unseenCount: feed.unseenArrivals) {
                        feed.requestScrollToBottom()
                    }
                    .environment(\.timelineTypography, typography)
                    .padding(.vertical, DensityToken.scrollChipMargin)
                    .padding(.trailing, DensityToken.scrollChipMargin)
                    Color.clear.frame(width: 0, height: 0)
                }
                .transition(.opacity)
            }
        }
        .background(Color(.systemBackground))
        .fullScreenCover(item: $viewerItem) { item in
            MediaViewerScreen(item: item)
        }
        .sheet(item: $reactionPicker) { request in
            // MATRIX-280: a merged chat's message reacts in its own room.
            let rowContext = rowContext.forRoom(request.roomId)
            if let roomId = rowContext.timeline?.room.id {
                TimelineReactionPickerSheet(client: client, roomId: roomId, imageLoader: imageLoader) { emoji in
                    rowContext.toggleReaction(key: emoji, on: request.itemId)
                }
            }
        }
        // MATRIX-252: Delete in a message's long-press menu.
        .timelineRedactionConfirmation(timelines: memberRouting?.timelines ?? timeline.map { [$0] } ?? [])
    }
}

/// The timeline with the composer over its bottom edge (MATRIX-86,
/// MATRIX-301).
///
/// The composer is a bottom safe area inset, so it stays over the home
/// indicator and the keyboard, and the timeline reads one number for all that
/// covers it. `TimelineContainer` goes under the composer and applies that
/// number as its content inset.
///
/// The composer has one place here for the life of the screen. iOS keeps no
/// drafts (MATRIX-253), so a composer that is made again loses its text.
struct ConversationLayout<TimelineContent: View, ComposerContent: View>: View {
    @ViewBuilder let timeline: TimelineContent
    @ViewBuilder let composer: ComposerContent

    var body: some View {
        timeline
            // The messages come before the composer for VoiceOver.
            .accessibilitySortPriority(1)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                composer
                    .background(alignment: .top) { ComposerFade() }
            }
    }
}

/// Hosts the controller's collection view in SwiftUI.
struct TimelineCollectionRepresentable: UIViewRepresentable {
    let feed: TimelineFeed
    let rowContext: TimelineRowContext
    /// The height at the newest end that the composer and the keyboard cover,
    /// with the gap over it (`TimelineComposerInset`).
    let bottomInset: CGFloat

    func makeCoordinator() -> TimelineCollectionController {
        TimelineCollectionController(feed: feed, rowContext: rowContext)
    }

    func makeUIView(context: Context) -> UICollectionView {
        context.coordinator.collectionView
    }

    /// Feed changes reach the controller through observation tracking, not
    /// through here. This only hands over a new row context and the inset.
    func updateUIView(_: UICollectionView, context: Context) {
        let controller = context.coordinator
        let old = controller.rowContext
        controller.rowContext = rowContext
        controller.rowContextDidChange(from: old)
        // The keyboard changes the inset in UIKit's keyboard animation, and this
        // runs in it, so the rows move with the composer.
        controller.setBottomInset(bottomInset)
    }

    static func dismantleUIView(_: UICollectionView, coordinator: TimelineCollectionController) {
        coordinator.stopRowUpdateDrain()
    }
}
