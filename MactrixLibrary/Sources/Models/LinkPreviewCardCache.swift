import Foundation
import Synchronization

/// The parsed link preview cards of the messages so far (MATRIX-338), so a
/// row update does not read and parse the event JSON again.
///
/// The row mapping runs for every SDK diff of an item: a reaction, a read
/// receipt, a profile. The JSON read that the parser needs is an FFI call
/// that also formats the whole item as text, so the mapping reads it once for
/// each version of a message and keeps the answer here.
///
/// A version is the event id with a hash of the event's latest JSON (the
/// SDK's `latestJson()`: the latest edit, else the original event). That
/// call gives only the JSON, so it is cheap next to the full read. Each
/// edit is a new version, also an edit that keeps the text and adds or
/// removes previews, as when Slack unfurls two links in two edits.
///
/// At most `capacity` entries. When it is full, the oldest half goes.
/// Safe from any thread: the mapping runs off the main actor.
public final class LinkPreviewCardCache: Sendable {
    public struct Key: Hashable, Sendable {
        public let eventId: String
        /// The hash of the latest JSON, for this process only.
        public let latestJSONHash: Int

        public init(eventId: String, latestJSON: String?) {
            self.eventId = eventId
            latestJSONHash = latestJSON?.hashValue ?? 0
        }
    }

    /// The cache of the app's timelines.
    public static let shared = LinkPreviewCardCache()

    public static let defaultCapacity = 2000

    private struct State {
        var cards: [Key: [LinkPreviewCard]] = [:]
        var order: [Key] = []
    }

    private let state = Mutex(State())
    private let capacity: Int

    public init(capacity: Int = defaultCapacity) {
        self.capacity = max(2, capacity)
    }

    /// The cards of `key`, from `read` on the first call for that key only.
    /// `read` runs outside the lock.
    public func cards(for key: Key, read: () -> [LinkPreviewCard]) -> [LinkPreviewCard] {
        if let cards = state.withLock({ $0.cards[key] }) {
            return cards
        }
        let cards = read()
        state.withLock { state in
            guard state.cards[key] == nil else { return }
            if state.order.count >= capacity {
                let dropped = state.order.prefix(capacity / 2)
                for old in dropped {
                    state.cards[old] = nil
                }
                state.order.removeFirst(dropped.count)
            }
            state.cards[key] = cards
            state.order.append(key)
        }
        return cards
    }

    /// How many versions the cache holds. For tests.
    public var count: Int {
        state.withLock { $0.cards.count }
    }

    /// True when a body may hold a link: the text or the HTML has "http".
    /// The mapping reads the event JSON only for such a message.
    public static func mayHoldLink(body: String, formattedBody: String?) -> Bool {
        body.range(of: "http", options: .caseInsensitive) != nil
            || formattedBody?.range(of: "http", options: .caseInsensitive) != nil
    }
}
