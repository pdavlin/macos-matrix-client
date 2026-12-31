import Foundation
@preconcurrency import LinkPresentation
import Models
import OSLog
import UniformTypeIdentifiers

/// The device side of the fetched link previews (MATRIX-341).
///
/// The rules live in `Models` (`FetchedLinkPreviewStore`, `LinkPreviewLinks`),
/// where they are unit-tested with a fake reader. This file gives the shared
/// store the LinkPresentation reader and its folder in the session caches.
/// LinkPresentation is no Matrix protocol logic: the SDK has no part in a
/// read of a web page (contract §11, 2026-12-31).
extension MatrixClient {
    /// Gives `FetchedLinkPreviewStore.shared` the reader and this session's
    /// folder, and loads its cache file, so the first layout of a row has
    /// the previews that an earlier launch read. Call it once the client
    /// exists, before a timeline shows. Only the app's client calls it: the
    /// notification service extension has no store.
    func configureFetchedLinkPreviews() {
        FetchedLinkPreviewStore.shared.configure(
            directory: URL.sessionCaches(for: storeID).appending(component: "LinkPreviews"),
            fetcher: LinkPresentationFetcher(),
            record: { result in
                AnalyticsRecorder.shared.record(.linkPreviewFetch(result: result))
            },
            report: { line in
                // A page that does not load is an expected answer, and the
                // store keeps it 10 minutes: debug level only.
                Logger.matrixClient.debug("\(line, privacy: .public)")
            }
        )
    }

    /// Stops the reads and drops the previews on sign-out, before the caches
    /// folder is removed, so no write makes the file again.
    func resetFetchedLinkPreviews() async {
        FetchedLinkPreviewStore.shared.configure(directory: nil, fetcher: nil)
        await FetchedLinkPreviewStore.shared.waitForCacheWrite()
    }

    /// Clears the music link titles (MATRIX-191) and the fetched link
    /// previews on sign-out. MATRIX-309: the objects of the process are
    /// cleared only if this session set them last. It is read again after
    /// each wait.
    func resetLinkStores() async {
        if Self.sharedStateOwner === self { await resetMusicLinkTitles() }
        if Self.sharedStateOwner === self { await resetFetchedLinkPreviews() }
    }
}

/// Reads a page's title, image and icon with LinkPresentation (MATRIX-341):
/// one `LPMetadataProvider` for each read, as Apple requires, with a
/// timeout of `timeout`. The provider loads the page on the device, so the
/// site sees the device's IP address.
///
/// The image is the provider's `imageProvider` (`og:image`, or the best
/// image it finds), else the `iconProvider` as a small icon. Both are
/// downsampled off the main actor (`LinkPreviewPicture`). `LPLinkMetadata`
/// has no description. `LPLinkView` is not used: it sizes itself later, and
/// the timeline rows are measured.
public struct LinkPresentationFetcher: LinkMetadataFetching {
    public static let timeout: TimeInterval = 15

    public init() {}

    @MainActor
    public func metadata(for url: URL) async throws -> FetchedLinkMetadata {
        let read = try await Self.read(url)
        let imageData = await Self.data(of: read.metadata.imageProvider)
        let iconData = imageData == nil ? await Self.data(of: read.metadata.iconProvider) : nil
        return await Self.metadata(title: read.metadata.title, imageData: imageData, iconData: iconData)
    }

    /// The provider's answer. Not `Sendable`: it stays on the main actor.
    private final class Read: @unchecked Sendable {
        let metadata: LPLinkMetadata

        init(_ metadata: LPLinkMetadata) {
            self.metadata = metadata
        }
    }

    /// The provider, for the cancel of the read.
    private final class Provider: @unchecked Sendable {
        let provider = LPMetadataProvider()
    }

    private struct NoMetadata: Error {}

    @MainActor
    private static func read(_ url: URL) async throws -> Read {
        let box = Provider()
        box.provider.timeout = timeout
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // The provider calls this once, also after a cancel, on a
                // queue of its own: the closure is @Sendable, so it is not
                // isolated to the main actor.
                box.provider.startFetchingMetadata(for: url) { @Sendable metadata, error in
                    if let metadata {
                        continuation.resume(returning: Read(metadata))
                    } else {
                        continuation.resume(throwing: error ?? NoMetadata())
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in box.provider.cancel() }
        }
    }

    /// The image data of an item provider, or nil.
    @MainActor
    private static func data(of provider: NSItemProvider?) async -> Data? {
        guard let provider, provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            // Called on a queue of the provider: not isolated.
            _ = provider.loadDataRepresentation(for: .image) { @Sendable data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    /// The downsampled pictures, off the main actor.
    private nonisolated static func metadata(title: String?, imageData: Data?, iconData: Data?) async -> FetchedLinkMetadata {
        let image = imageData.flatMap { LinkPreviewPicture.downsampled($0, maxPixelSize: LinkPreviewPicture.maxImagePixelSize) }
        let icon = image == nil
            ? iconData.flatMap { LinkPreviewPicture.downsampled($0, maxPixelSize: LinkPreviewPicture.maxIconPixelSize) }
            : nil
        return FetchedLinkMetadata(title: title, image: image, icon: icon)
    }
}
