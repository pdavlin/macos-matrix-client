import Foundation

/// The iPhone rail drawer (MATRIX-277): the Inbox, the spaces, and the labels
/// of the Mac rail, in a panel at the leading edge of the room list.
///
/// The drawer is open, closed, or between the two while a finger moves it.
/// A swipe from the leading screen edge opens it with the finger; a swipe to
/// the leading side closes it. When the finger lifts, the drawer settles open
/// or closed by how far it is and how fast the finger moved.
public struct ChatListRailDrawer: Equatable, Sendable {
    /// The open fraction past which a drag that ends slowly settles open.
    public static let settleThreshold = 0.5
    /// The horizontal speed, in points per second, at which a drag that ends
    /// settles in its direction, whatever the open fraction.
    public static let flickSpeed = 500.0
    /// The widest drawer, in points.
    public static let maximumWidth = 320.0
    /// The drawer's part of a narrow screen.
    public static let screenFraction = 0.82

    /// The state the drawer settles in when no finger moves it.
    public private(set) var isOpen: Bool
    /// The open fraction, 0...1, while a finger moves the drawer, else nil.
    public private(set) var dragProgress: Double?

    public init(isOpen: Bool = false) {
        self.isOpen = isOpen
    }

    /// How far the drawer is open: 0 is closed, 1 is open.
    public var progress: Double {
        dragProgress ?? (isOpen ? 1 : 0)
    }

    /// Whether any part of the drawer is on the screen.
    public var isShown: Bool {
        progress > 0
    }

    /// The drawer's width on a screen of `screenWidth` points.
    public static func width(forScreenWidth screenWidth: Double) -> Double {
        max(0, min(screenWidth * screenFraction, maximumWidth))
    }

    public mutating func open() {
        isOpen = true
        dragProgress = nil
    }

    public mutating func close() {
        isOpen = false
        dragProgress = nil
    }

    /// A finger moves the drawer. From closed, the drawer opens with the
    /// finger; from open, it closes with it.
    ///
    /// - Parameters:
    ///   - translation: the finger's horizontal move since the drag began,
    ///     positive to the trailing side.
    ///   - width: the drawer's width.
    public mutating func drag(translation: Double, width: Double) {
        guard width > 0 else { return }
        let start = isOpen ? 1.0 : 0.0
        dragProgress = min(max(start + translation / width, 0), 1)
    }

    /// The finger lifts. A fast move settles in its direction; a slow one
    /// settles open past `settleThreshold`, else closed.
    ///
    /// - Parameters:
    ///   - translation: the finger's horizontal move since the drag began.
    ///   - velocity: the finger's horizontal speed, positive to the trailing
    ///     side.
    ///   - width: the drawer's width.
    public mutating func endDrag(translation: Double, velocity: Double, width: Double) {
        drag(translation: translation, width: width)
        if velocity > Self.flickSpeed {
            isOpen = true
        } else if velocity < -Self.flickSpeed {
            isOpen = false
        } else {
            isOpen = progress >= Self.settleThreshold
        }
        dragProgress = nil
    }

    /// The system took the touch: the drawer goes back to where it was.
    public mutating func cancelDrag() {
        dragProgress = nil
    }

    /// Whether a drag on the open drawer closes it: a move to the leading
    /// side that is more horizontal than vertical. A vertical move scrolls
    /// the drawer's list.
    public static func isClosingDrag(horizontal: Double, vertical: Double) -> Bool {
        horizontal < 0 && abs(horizontal) > abs(vertical)
    }
}

public extension ChatListRailFilter {
    /// The text an iOS scene stores for the selection (MATRIX-277):
    /// "inbox", "space:<room ID>", or "label:<label ID>".
    var storageValue: String {
        switch self {
        case .inbox: "inbox"
        case let .space(id): "space:\(id)"
        case let .label(id): "label:\(id)"
        }
    }

    /// The selection an iOS scene restores from `storageValue`. A value it
    /// cannot read is the Inbox.
    init(storageValue: String?) {
        guard let storageValue, let colon = storageValue.firstIndex(of: ":") else {
            self = .inbox
            return
        }
        let id = String(storageValue[storageValue.index(after: colon)...])
        switch storageValue[..<colon] {
        case "space" where !id.isEmpty:
            self = .space(id)
        case "label" where !id.isEmpty:
            self = .label(id)
        default:
            self = .inbox
        }
    }
}

public extension ChatListFilter {
    /// The iOS chat list's title with a rail selection (MATRIX-277), as the
    /// Mac names its list: the space's or the label's name, with the list
    /// filter after it when that is not the Inbox ("Work · Low Priority").
    /// With no rail name, `iosListTitle`.
    ///
    /// - Parameter railName: the selected space's or label's name, or nil
    ///   for the Inbox.
    func iosListTitle(railName: String?) -> String {
        guard let railName else { return iosListTitle }
        return self == .inbox ? railName : "\(railName) · \(title)"
    }
}
