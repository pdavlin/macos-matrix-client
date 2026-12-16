import Foundation

/// How a message row renders.
///
/// Coarse enough to compute once at map time from content the SDK item
/// already carries, and specific enough that `NSHostingView` recycling hands
/// a row a view whose subview tree it can actually reuse (S-34). A text row
/// and an image row share no layout, so sharing a reuse identifier forced
/// SwiftUI to rebuild the tree on every recycle.
public enum MessageRowKind: String, Hashable, CaseIterable {
    /// Text, notice, and emote bodies: a wrapped text layout.
    case text
    /// Image, video, gallery, and sticker bodies: a sized media layout.
    case media
    /// Audio and file bodies: a fixed-height attachment layout.
    case attachment
    /// Polls, redactions, locations, and anything else message-like.
    case other
}

/// Platform-neutral view-model for a single timeline row.
///
/// Row views and layout math consume this type instead of SDK types so the
/// row layer can live in `MactrixLibrary` and port to iOS. SDK
/// `TimelineItem`s are mapped onto this model in the app target, next to the
/// other SDK conformances.
///
/// Most cases mirror the SDK's item shape. `typingIndicator` and
/// `paginationActivity` are container-owned decoration rows with no SDK item
/// behind them: modelling them as rows keeps one index space for row heights,
/// the height cache, and the scroll anchor, instead of an offset that every
/// index-taking call site would have to remember.
public enum TimelineRow {
    /// A message-like event (SDK `.msgLike` content). The event carries the
    /// message content; rows render it back through the SDK conformance.
    ///
    /// `heightFingerprint` is computed at map time, from the same content the
    /// row view lays out, and is what lets the update path tell a height-neutral
    /// mutation from one that has to be re-measured (MATRIX-63).
    case message(
        uniqueId: String,
        event: any EventTimelineItem,
        kind: MessageRowKind,
        heightFingerprint: TimelineRowHeightFingerprint
    )
    /// Any event that is not message-like, with its display name.
    case state(uniqueId: String, event: any EventTimelineItem, name: String)
    /// A non-event row (day divider, read marker, timeline start).
    case virtual(uniqueId: String, item: VirtualTimelineItem)
    /// Who is currently typing, rendered at the newest end (D-3).
    case typingIndicator(uniqueId: String, names: [String])
    /// Back-pagination is in flight, rendered at the oldest end (D-2).
    case paginationActivity(uniqueId: String)
    /// The last back-pagination failed and can be retried, rendered at the
    /// oldest end in place of the activity row.
    case paginationFailure(uniqueId: String, message: String)
    /// An SDK item that is neither event nor virtual.
    ///
    /// The mapping stays total on purpose. Dropping such an item would
    /// desynchronize the row array from the SDK-ordered item array, and every
    /// index the diff carries would then point at the wrong row.
    case unsupported(uniqueId: String)

    /// Opaque stable identifier of the source timeline item. Row identity,
    /// diffing, and view reuse are keyed off this string.
    public var uniqueId: String {
        switch self {
        case let .message(uniqueId, _, _, _):
            return uniqueId
        case let .state(uniqueId, _, _):
            return uniqueId
        case let .virtual(uniqueId, _):
            return uniqueId
        case let .typingIndicator(uniqueId, _):
            return uniqueId
        case let .paginationActivity(uniqueId):
            return uniqueId
        case let .paginationFailure(uniqueId, _):
            return uniqueId
        case let .unsupported(uniqueId):
            return uniqueId
        }
    }

    /// Stable reuse identifier for the row's view.
    ///
    /// Granularity matters: `NSTableView` hands back any view registered
    /// under the same identifier, and `NSHostingView` only reuses its subview
    /// tree when the new root view has the same shape. Splitting by message
    /// kind, by whether a reaction strip is present, and by whether the row
    /// draws a profile header (MATRIX-68) keeps a recycled view structurally
    /// compatible with the row it is about to render. The gap band is not in
    /// it: a gap is a padding value, not a different tree.
    public var reuseId: String {
        switch self {
        case let .message(_, _, kind, fingerprint):
            let continuation = fingerprint.grouping.isContinuation ? ".continuation" : ""
            let reactions = fingerprint.hasReactions ? ".reactions" : ""
            return "message.\(kind.rawValue)\(continuation)\(reactions)"
        case .state:
            return "state"
        case let .virtual(_, item):
            return "virtual.\(item.reuseIdSuffix)"
        case .typingIndicator:
            return "typingIndicator"
        case .paginationActivity:
            return "paginationActivity"
        case .paginationFailure:
            return "paginationFailure"
        case .unsupported:
            return "unsupported"
        }
    }

    /// Height-relevant content fingerprint, for the rows that carry one
    /// (MATRIX-63).
    ///
    /// Nil for every row that is not a message. Those rows are not fingerprinted
    /// — a state event's content does not mutate in place, and the decoration
    /// rows carry their content in their identity — and a nil fingerprint means
    /// "measure it", so they keep the behaviour they had.
    public var heightFingerprint: TimelineRowHeightFingerprint? {
        switch self {
        case let .message(_, _, _, fingerprint):
            return fingerprint
        case .state, .virtual, .typingIndicator, .paginationActivity, .paginationFailure, .unsupported:
            return nil
        }
    }

    /// True for rows the container owns rather than the SDK.
    public var isDecoration: Bool {
        switch self {
        case .typingIndicator, .paginationActivity, .paginationFailure:
            return true
        case .message, .state, .virtual, .unsupported:
            return false
        }
    }
}

public extension VirtualTimelineItem {
    /// Reuse-identifier suffix. Virtual rows are all dividers, but a date
    /// divider carries a formatted label the other two do not, so they get
    /// separate recycling pools.
    var reuseIdSuffix: String {
        switch self {
        case .dateDivider:
            return "dateDivider"
        case .readMarker:
            return "readMarker"
        case .timelineStart:
            return "timelineStart"
        case .mergedSource:
            return "mergedSource"
        case .threadReplies:
            return "threadReplies"
        }
    }
}
