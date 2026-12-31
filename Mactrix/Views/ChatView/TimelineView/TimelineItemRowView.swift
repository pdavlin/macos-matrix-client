import MatrixRustSDK
import Models
import OSLog
import SwiftUI
import Tokens
import UI

// The timeline spike compiles this file without Core (see spike/GATE.md).
#if canImport(Core)
    import Core
#endif

/// The SwiftUI view one timeline row renders, both in the table and in the
/// offscreen measurement host. One view for both, so a measured height is the
/// height the row draws at.
struct TimelineItemRowView: View {
    let row: TimelineRow
    let timeline: LiveTimeline?

    let appState: AppState
    let windowState: WindowState

    /// Whether the timeline's floating hover bar shows for this row
    /// (MATRIX-145). The row draws its hover background from it. It never
    /// changes the row's height, so the offscreen measurement leaves it
    /// false.
    let isHovered: Bool

    @AppStorage(TypographyToken.fontSizeStorageKey) private var fontSize = TypographyToken.defaultBaseFontSize

    init(
        row: TimelineRow,
        timeline: LiveTimeline?,
        coordinator: TimelineViewRepresentable.Coordinator,
        isHovered: Bool = false
    ) {
        self.row = row
        self.timeline = timeline
        self.appState = coordinator.appState
        self.windowState = coordinator.windowState
        self.isHovered = isHovered
    }

    /// D-3: read receipts render in direct rooms only. A group room's receipt
    /// pile churns on every member's read and tells the reader nothing.
    private var showsReadReceipts: Bool {
        timeline?.room.roomInfo?.isDirect == true
    }

    /// The account's global profile avatar (MATRIX-163). The client holds one
    /// observable value, so a change redraws the rows without an SDK call.
    /// The spike's stand-in client has no profile.
    private var ownAccountAvatarUrl: String? {
        #if canImport(Core)
            appState.matrixClient?.ownAvatarUrl
        #else
            nil
        #endif
    }

    /// Names a custom emoji reaction key for the chip's tooltip
    /// (MATRIX-166): a scan of the room's image packs in memory. The spike's
    /// stand-in client has no packs.
    private var reactionEmojiName: (@MainActor (String) -> String?)? {
        #if canImport(Core)
            guard let client = appState.matrixClient, let roomId = timeline?.room.id else { return nil }
            return { url in client.imagePacks.shortcode(forImageUrl: url, inRoom: roomId) }
        #else
            nil
        #endif
    }

    /// The user's profile image on the service of this row's room
    /// (MATRIX-165): the Slack image of the room's workspace. `timeline` is
    /// the row's own timeline, so a merged chat reads each member room. The
    /// store is observable, so the row redraws when the answer arrives, with
    /// no SDK call per row.
    private var ownServiceAvatarUrl: String? {
        #if canImport(Core)
            timeline.flatMap { appState.matrixClient?.ownServiceAvatars.avatarUrl(forRoom: $0.room.id) }
        #else
            nil
        #endif
    }

    @ViewBuilder
    var contentView: some View {
        switch row {
        case let .message(_, event, _, fingerprint):
            if let event = event as? MatrixRustSDK.EventTimelineItem, case let .msgLike(content: content) = event.content {
                // The grouping rides in the fingerprint so a change to it is a
                // height change the cache sees (MATRIX-68). The container
                // derives it; the view only draws it.
                ChatMessageView(
                    timeline: timeline,
                    event: event,
                    msg: content,
                    grouping: fingerprint.grouping,
                    bodyGeometry: fingerprint.body,
                    // MATRIX-341: the bundled cards, then the fetched ones of
                    // the store, which the measure reads too.
                    linkPreviews: FetchedLinkPreviewStore.shared.cards(adding: fingerprint.fetchableLinks, to: fingerprint.linkPreviews)
                )
                // Reads the fetched cards while the row shows. A measured row
                // runs no task (MATRIX-220).
                .showsFetchedLinkPreviews(fingerprint.fetchableLinks)
            } else {
                logAndShow("Message", log: "Message row did not resolve to an SDK event with msg-like content")
            }
        case let .state(_, event, name):
            if let event = event as? MatrixRustSDK.EventTimelineItem {
                UI.GenericEventView(event: event, name: name)
            } else {
                logAndShow(name, log: "State row did not resolve to an SDK event")
            }
        case let .virtual(_, item):
            UI.VirtualItemView(item: item)
                .environment(\.chatBadgeImageLoader, appState.matrixClient)
        case let .typingIndicator(_, names):
            UI.TypingIndicatorRow(names: names)
        case .paginationActivity:
            UI.PaginationActivityRow()
        case let .paginationFailure(_, message):
            UI.PaginationFailureRow(message: message) {
                timeline?.retryPagination()
            }
        case .unsupported:
            // Height is clamped to 1pt by the measurement layer, so an
            // unrenderable item occupies a row without showing anything.
            EmptyView()
        }
    }

    private func logAndShow(_ text: String, log message: String) -> some View {
        Logger.timelineRowMapping.warning("\(message, privacy: .public)")
        return Text(text)
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                contentView
                    .environment(appState)
                    .environment(windowState)
            }
        }
        .environment(\.timelineTypography, TimelineTypography(base: CGFloat(fontSize)))
        .environment(\.timelineShowsReadReceipts, showsReadReceipts)
        .environment(\.timelineRowIsHovered, isHovered)
        .environment(\.ownAccountAvatarUrl, ownAccountAvatarUrl)
        .environment(\.reactionEmojiName, reactionEmojiName)
        .environment(\.ownServiceAvatarUrl, ownServiceAvatarUrl)
    }
}
