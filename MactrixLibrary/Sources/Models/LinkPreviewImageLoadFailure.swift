import Foundation

/// Why the image of a link preview card did not load (MATRIX-338), and
/// whether a new load can fix it.
///
/// A permanent failure takes the image box away for the life of the process,
/// and the row is measured again. A transient one keeps the box with its
/// placeholder, so the row height does not change, and the cell loads again
/// when it next appears. `Core` maps the SDK's errors to this type, and the
/// iOS card maps a decode failure.
public enum LinkPreviewImageLoadFailure: Error, Equatable, Sendable {
    /// The SDK refused the image as a media source: a bad MXC URI or file.
    case refusedSource
    /// The homeserver answered with a Matrix error that a new load does not
    /// fix (`permanentErrorCodes`).
    case homeserver(errcode: String)
    /// The data is not an image.
    case undecodable
    /// No network, a timeout, an HTTP error with no Matrix error body, any
    /// other Matrix error, or an error of another type.
    case transient

    /// The Matrix error codes of a media download that a new load does not
    /// fix: no such media, no access to it, or too large.
    public static let permanentErrorCodes: Set<String> = ["M_NOT_FOUND", "M_FORBIDDEN", "M_TOO_LARGE"]

    /// The failure for a Matrix error code of the homeserver.
    public static func homeserverFailure(errcode: String) -> LinkPreviewImageLoadFailure {
        permanentErrorCodes.contains(errcode) ? .homeserver(errcode: errcode) : .transient
    }

    public var isPermanent: Bool {
        self != .transient
    }

    /// True if a load that failed with `error` must not be tried again: a
    /// permanent failure of this type. Any other error is transient.
    public static func isPermanent(_ error: Error) -> Bool {
        (error as? LinkPreviewImageLoadFailure)?.isPermanent ?? false
    }
}
