import Foundation
@preconcurrency import LinkPresentation
import Models
import OSLog
import UniformTypeIdentifiers
import Utils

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
        // A test host gets no reader, so no test asks a real site.
        let isTestHost = LinkPresentationFetcher.isTestProcess
        FetchedLinkPreviewStore.shared.configure(
            directory: URL.sessionCaches(for: storeID).appending(component: "LinkPreviews"),
            fetcher: isTestHost ? nil : LinkPresentationFetcher(),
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

    /// Stops the reads and drops the previews on sign-out, and waits for the
    /// stopped reads and the cache write, before the caches folder is
    /// removed: no late read or write makes a file again (MATRIX-170).
    func resetFetchedLinkPreviews() async {
        await FetchedLinkPreviewStore.shared.reset()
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
    /// The budget of one read: the page and its image together.
    public static let timeout: TimeInterval = 15

    public init() {}

    /// True in an XCTest or Swift Testing process. The reader then reads no
    /// page, so no test can start a real `LPMetadataProvider`.
    static var isTestProcess: Bool {
        SessionRestorePolicy.isTestHost(environment: ProcessInfo.processInfo.environment)
            || NSClassFromString("XCTestCase") != nil
    }

    private struct NoMetadata: Error {}
    private struct NotInTests: Error {}

    @MainActor
    public func metadata(for url: URL) async throws -> FetchedLinkMetadata {
        guard !Self.isTestProcess else { throw NotInTests() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(Self.timeout))
        let read = try await Self.read(url)
        // The image gets the rest of the budget. If it does not come in
        // time, the read gives the title with no image.
        var remaining: Duration {
            max(.zero, clock.now.duration(to: deadline))
        }
        let imageData = await Self.data(of: read.metadata.imageProvider, within: remaining)
        let iconData = imageData == nil ? await Self.data(of: read.metadata.iconProvider, within: remaining) : nil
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

    /// The image data of an item provider, or nil if it has none, or if it
    /// does not come within `limit` or before the task's cancel. A late load
    /// is cancelled.
    @MainActor
    private static func data(of provider: NSItemProvider?, within limit: Duration) async -> Data? {
        guard let provider, limit > .zero, provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return nil }
        let load = LinkImageLoad()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                load.start(continuation)
                // Called on a queue of the provider: not isolated.
                let progress = provider.loadDataRepresentation(for: .image) { @Sendable data, _ in
                    load.finish(data)
                }
                load.cancelsOnTimeout(progress, after: limit)
            }
        } onCancel: {
            load.finish(nil)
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

/// One image load: the first of the data, the timeout and the cancel
/// resumes the caller, and the others do nothing.
private final class LinkImageLoad: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Never>?
    private var isFinished = false
    private var progress: Progress?
    private var timer: Task<Void, Never>?

    func start(_ continuation: CheckedContinuation<Data?, Never>) {
        let finished = lock.withLock {
            self.continuation = continuation
            return isFinished
        }
        if finished {
            finish(nil, force: true)
        }
    }

    func cancelsOnTimeout(_ progress: Progress, after limit: Duration) {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled else { return }
            self?.finish(nil)
        }
        let finished = lock.withLock {
            self.progress = progress
            self.timer = timer
            return isFinished
        }
        if finished {
            progress.cancel()
            timer.cancel()
        }
    }

    /// What one finish ends.
    private struct Pending {
        var continuation: CheckedContinuation<Data?, Never>?
        var progress: Progress?
        var timer: Task<Void, Never>?
    }

    func finish(_ data: Data?, force: Bool = false) {
        let pending: Pending = lock.withLock {
            guard !isFinished || force else { return Pending() }
            isFinished = true
            defer {
                self.continuation = nil
                self.progress = nil
                self.timer = nil
            }
            return Pending(continuation: self.continuation, progress: self.progress, timer: self.timer)
        }
        pending.continuation?.resume(returning: data)
        if data == nil {
            pending.progress?.cancel()
        }
        pending.timer?.cancel()
    }
}
