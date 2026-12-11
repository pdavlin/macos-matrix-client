#if os(macOS)
    import AppKit
    import Models
    import UniformTypeIdentifiers

    /// What a pasteboard holds for a paste or a drop into a Mac composer, and
    /// the paste rule for it (MATRIX-106, MATRIX-288).
    ///
    /// The composer text view and the broadcast sheet read the pasteboard
    /// here. The rule itself is `ComposerPasteDecision`.
    public struct ComposerPasteboardContent: Equatable {
        /// The composer's own draft text, with mention chips. A copy from a
        /// composer writes it.
        public static let draftTextType = NSPasteboard.PasteboardType("io.davlin.matrixclient.composer-draft-text")

        /// The image types the composer reads (`PastedImage.readableTypes`).
        /// The text view adds them to its readable types, so the Paste menu
        /// item is enabled for an image with no text (a screenshot copy).
        public static let imageTypes: [NSPasteboard.PasteboardType] = PastedImage.readableTypes.map {
            NSPasteboard.PasteboardType($0.identifier)
        }

        public let decision: ComposerPasteDecision
        public let fileURLs: [URL]
        public let imageType: UTType?

        /// Reads the types of a pasteboard. It reads no image data.
        ///
        /// - Parameter pasteboard: the general pasteboard for a paste, or the
        ///   dragging pasteboard for a drop.
        public init(reading pasteboard: NSPasteboard) {
            let types = pasteboard.types ?? []
            fileURLs = pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL] ?? []
            imageType = PastedImage.preferredType(from: types.compactMap { UTType($0.rawValue) })
            decision = ComposerPasteDecision.decide(
                hasDraftText: types.contains(Self.draftTextType),
                fileURLCount: fileURLs.count,
                hasImageData: imageType != nil,
                hasText: Self.hasText(pasteboard)
            )
        }

        /// The bytes of `imageType`, for `.attachImage`.
        ///
        /// - Parameter pasteboard: the pasteboard this content came from.
        /// - Returns: the image data, or nil if there is no image type or no
        ///   data for it.
        public func imageData(from pasteboard: NSPasteboard) -> Data? {
            imageType.flatMap { pasteboard.data(forType: NSPasteboard.PasteboardType($0.identifier)) }
        }

        /// Whether the pasteboard has plain text that is more than the
        /// address of a copied web image.
        ///
        /// Rich text alone does not count: a browser writes HTML or RTFD with
        /// a copied image, and every app that copies text writes plain text
        /// too. A browser also writes the image's address as plain text and
        /// as a URL. Plain text that is only that URL does not count.
        private static func hasText(_ pasteboard: NSPasteboard) -> Bool {
            guard
                let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !text.isEmpty
            else { return false }
            let url = NSURL(from: pasteboard)?.absoluteString ?? pasteboard.string(forType: .URL)
            return text != url
        }
    }
#endif
