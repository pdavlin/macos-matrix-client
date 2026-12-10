import Foundation
import UniformTypeIdentifiers

/// The image format the composer sends for a photo, a pasted image, or a
/// dropped image (MATRIX-285).
///
/// The iPhone camera saves HEIC. Many Matrix clients and the bridges (Slack,
/// Google Chat, GroupMe) cannot show HEIC, and `MediaSendKind` sends it as a
/// file. So the app converts a HEIC or HEIF image to JPEG before send, and a
/// TIFF to PNG (the Mac paste rule, `PastedImage.convertsToPNG`). Other types
/// go as they are. A file from the file picker is never converted, as on the
/// Mac.
public enum ImageSendFormat {
    /// The JPEG quality of a converted photo, from 0 to 1.
    public static let jpegQuality = 0.9

    /// The HEIF family: HEIC, HEIF, a HEIC sequence, and AVC images.
    static let heifTypes: [UTType] = [.heic, .heif]
        + [UTType("public.heics"), UTType("public.avci")].compactMap(\.self)

    /// The type to convert an image to before send.
    ///
    /// - Parameter contentType: the type of the image bytes.
    /// - Returns: `.jpeg` for the HEIF family, `.png` for TIFF, and nil to
    ///   send the bytes as they are.
    public static func conversion(for contentType: UTType) -> UTType? {
        if heifTypes.contains(where: { contentType.conforms(to: $0) }) {
            return .jpeg
        }
        if PastedImage.convertsToPNG(contentType) {
            return .png
        }
        return nil
    }

    /// The filename after a conversion: the same name with the extension of
    /// the new type, for example `IMG_0042.HEIC` to `IMG_0042.jpg`.
    ///
    /// - Parameters:
    ///   - filename: the name before the conversion.
    ///   - type: the type after the conversion.
    public static func filename(_ filename: String, convertedTo type: UTType) -> String {
        let stem = (filename as NSString).deletingPathExtension
        let fileExtension = type.preferredFilenameExtension ?? "bin"
        return "\(stem.isEmpty ? "Image" : stem).\(fileExtension)"
    }
}

/// What the composer takes from one item of an iOS paste or drop: an item
/// provider with its type identifiers (MATRIX-285).
///
/// The Mac reads one pasteboard with file URLs and image types. On iOS each
/// item is an `NSItemProvider`: a file from Files carries the file's own type
/// (for example `com.adobe.pdf`), and a photo carries its image types. This
/// type classifies one item, and `ComposerItemPlan` applies the shared paste
/// rule (`ComposerPasteDecision`) to all of them.
public enum ComposerItemKind: Equatable, Sendable {
    /// Text, rich text, or a web link: the text view pastes or drops it.
    case text
    /// An image, loaded as the given type.
    case image(UTType)
    /// Any other file, loaded as the given type.
    case file(UTType)
    /// No type the composer knows.
    case unknown

    /// - Parameter typeIdentifiers: the item's registered type identifiers,
    ///   best first.
    public init(typeIdentifiers: [String]) {
        let types = typeIdentifiers.compactMap { UTType($0) }
        // Text wins, as on the Mac: an app that copies text often adds a
        // picture of it. A file URL is a file, not text.
        if types.contains(where: Self.isText) {
            self = .text
        } else if let image = PastedImage.preferredType(from: types) ?? types.first(where: { $0.conforms(to: .image) }) {
            self = .image(image)
        } else if let file = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) }) {
            self = .file(file)
        } else {
            self = .unknown
        }
    }

    private static func isText(_ type: UTType) -> Bool {
        type.conforms(to: .text) || (type.conforms(to: .url) && !type.conforms(to: .fileURL))
    }
}

/// The paste or drop rule for the items of an iOS paste or drop
/// (MATRIX-285): the Mac rule (`ComposerPasteDecision`) over item kinds.
public struct ComposerItemPlan: Equatable, Sendable {
    /// One item to attach: its index in the paste or drop, and the type to
    /// load it as.
    public struct Take: Equatable, Sendable {
        public let index: Int
        public let contentType: UTType
        public let isImage: Bool
    }

    public let decision: ComposerPasteDecision
    /// The items to attach, in paste order. Empty for `.text`.
    public let takes: [Take]

    /// - Parameter items: the kind of each item, in paste order.
    public init(items: [ComposerItemKind]) {
        var files: [Take] = []
        var images: [Take] = []
        var all: [Take] = []
        var hasText = false
        for (index, item) in items.enumerated() {
            switch item {
            case .text:
                hasText = true
            case let .image(type):
                let take = Take(index: index, contentType: type, isImage: true)
                images.append(take)
                all.append(take)
            case let .file(type):
                let take = Take(index: index, contentType: type, isImage: false)
                files.append(take)
                all.append(take)
            case .unknown:
                break
            }
        }
        decision = ComposerPasteDecision.decide(
            hasDraftText: false,
            fileURLCount: files.count,
            hasImageData: !images.isEmpty,
            hasText: hasText
        )
        switch decision {
        case .text:
            takes = []
        case .attachFiles:
            // Files and images together, in paste order: a drag of several
            // items from Files can hold both.
            takes = all
        case .attachImage:
            takes = images
        }
    }

    /// - Parameter typeIdentifiers: each item's type identifiers, in paste
    ///   order.
    public init(typeIdentifiers: [[String]]) {
        self.init(items: typeIdentifiers.map(ComposerItemKind.init(typeIdentifiers:)))
    }
}

/// The filename of a pasted or dropped item (MATRIX-285).
public enum ComposerItemName {
    /// - Parameters:
    ///   - suggestedName: the item provider's suggested name, or nil.
    ///   - contentType: the type the item loads as.
    ///   - isImage: true for an image item.
    ///   - date: the paste time, for the name of an image with no name.
    ///   - timeZone: the time zone for the date. Tests set it.
    /// - Returns: the suggested name, with the extension of `contentType` if
    ///   its extension is not of that type. With no suggested name, an image
    ///   gets the Mac's pasted image name (`PastedImage.filename`) and a file
    ///   gets `Attachment`.
    public static func filename(
        suggestedName: String?,
        contentType: UTType,
        isImage: Bool,
        date: Date,
        timeZone: TimeZone = .current
    ) -> String {
        let name = suggestedName?
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty else {
            if isImage {
                return PastedImage.filename(date: date, contentType: contentType, timeZone: timeZone)
            }
            return contentType.preferredFilenameExtension.map { "Attachment.\($0)" } ?? "Attachment"
        }
        let current = (name as NSString).pathExtension
        let currentType = current.isEmpty ? nil : UTType(filenameExtension: current)
        if currentType?.conforms(to: contentType) == true {
            return name
        }
        guard let fileExtension = contentType.preferredFilenameExtension else { return name }
        // A known extension of another type is replaced, for example a
        // photo named `IMG_0042.HEIC` that loads as JPEG. An unknown one is
        // part of the name.
        if let currentType, currentType.isDeclared {
            return "\((name as NSString).deletingPathExtension).\(fileExtension)"
        }
        return "\(name).\(fileExtension)"
    }
}
