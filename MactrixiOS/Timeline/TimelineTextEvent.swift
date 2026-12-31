import Models

/// An event that carries its own body text and reaction pills. Only the DEBUG
/// fixture conforms; SDK rows render from SDK content.
protocol TimelineTextEvent: Models.EventTimelineItem {
    var body: String { get }
    /// An HTML body, rendered instead of `body` as SDK text is.
    var formattedBody: String? { get }
    /// Media drawn instead of the text.
    var media: TimelineMedia? { get }
    /// The message this one replies to, as its preview draws it.
    var quotedReply: ComposerReply? { get }
    var reactionPills: [TimelineReactionPill] { get }
    /// The thread summary the row's chip draws, or nil (MATRIX-245).
    var threadSummary: (any Models.ThreadSummary)? { get }
}

extension TimelineTextEvent {
    /// The fixture and the gate rows have no thread.
    var threadSummary: (any Models.ThreadSummary)? { nil }
}
