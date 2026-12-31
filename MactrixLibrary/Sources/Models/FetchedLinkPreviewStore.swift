import Foundation

/// The link previews that this device reads from the linked pages
/// (MATRIX-341), for the links of a message with no bundled preview
/// (`LinkPreviewLinks`), with a disk cache. Patrick decided on 2026-12-31
/// that the device reads the page itself: each linked site sees the
/// device's IP address and the time.
///
/// The row view and the timeline's height measure ask `cards(adding:to:)`
/// while they draw, so a preview that the store holds is in the first
/// layout of the row. A row that shows calls `show(_:)` for its links, and
/// the store reads the metadata of each link it has no answer for. When the
/// cards of a link change, the store changes `entries` (observed, so the
/// shown rows draw again) and posts `didChange`, so the timeline measures
/// the rows of that link again.
///
/// Rules (contract §11, 2026-12-31, MATRIX-341):
/// - The key of a link is `LinkPreviewLinks.key(for:)`. The store is one
///   for all rooms.
/// - A preview (a title or an image) lives `previewLifetime` (7 days), a
///   page with nothing for a card `noMetadataLifetime` (1 day), and a failed
///   read `errorLifetime` (10 minutes). While an answer lives, the store
///   makes no read for the link. A preview whose time is over still shows
///   until a new read replaces it, so a row does not change its height for
///   the clock: a new preview, and a page with nothing, change it, and post
///   `didChange`. A failed read keeps the old preview.
/// - One read per link at a time. At most `maxConcurrentFetches` reads run
///   at once, the others wait in order. A read that waits when no shown row
///   wants its link any more does not run.
/// - The image and the icon go to disk downsampled (`LinkPreviewPicture`),
///   in `Images` in the store's folder, before the preview shows. The image
///   box takes the image's saved size, so the row height is final when the
///   preview arrives.
/// - The cache file holds the previews, the misses and their expiry dates,
///   at most `capacity` entries. Never a page body. Analytics gets counts
///   only (`AnalyticsEvent.linkPreviewFetch`), never a URL or a host.
/// - Off in Settings (`LinkPreviewPreferences`), the store reads nothing
///   and gives no card.
///
/// The store has no network of its own: `configure` gives it the reader
/// (LinkPresentation in `Core`) and the folder, so tests run with a fake.
/// The notification service extension, the in-app banner and the chat list
/// draw no timeline row, so they never read.
@MainActor @Observable
public final class FetchedLinkPreviewStore {
    /// The store of the app's session. `Core` configures it when the client
    /// starts.
    public static let shared = FetchedLinkPreviewStore()

    /// Posted on the main thread when the cards of links change.
    /// `userInfo[changedKeysKey]` holds their keys (`LinkPreviewLinks.key`).
    public nonisolated static let didChange = Notification.Name("MactrixFetchedLinkPreviewsDidChange")
    /// The `userInfo` key of `didChange`: a `[String]`.
    public nonisolated static let changedKeysKey = "keys"

    public nonisolated static let previewLifetime: TimeInterval = 7 * 24 * 60 * 60
    public nonisolated static let noMetadataLifetime: TimeInterval = 24 * 60 * 60
    public nonisolated static let errorLifetime: TimeInterval = 10 * 60
    public nonisolated static let maxConcurrentFetches = 4
    public nonisolated static let capacity = 1000
    nonisolated static let cacheFileName = "LinkPreviews.json"
    nonisolated static let imagesFolderName = "Images"

    /// The live previews by key. `cards(adding:to:)` reads it, so a change
    /// draws the shown rows again.
    private(set) var entries: [String: Entry] = [:]
    /// The Settings switch. `cards(adding:to:)` reads it.
    public private(set) var isEnabled: Bool
    /// The expiry dates of the misses (no metadata, a failed read) by key.
    /// Not observed: a miss changes nothing on screen.
    @ObservationIgnored private var misses: [String: Date] = [:]

    @ObservationIgnored private var fetcher: (any LinkMetadataFetching)?
    @ObservationIgnored private var directory: URL?
    @ObservationIgnored private var record: @MainActor (AnalyticsEvent.LinkPreviewResult) -> Void = { _ in }
    @ObservationIgnored private var report: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let defaults: UserDefaults

    @ObservationIgnored private var fetches: [String: Task<Void, Never>] = [:]
    /// How many shown rows want each link, and the link.
    @ObservationIgnored private var demand: [String: (url: URL, count: Int)] = [:]
    @ObservationIgnored private var runningFetches = 0
    @ObservationIgnored private var waitingFetches: [CheckedContinuation<Void, Never>] = []
    /// The keys that the cache file gave and that no row showed yet. The
    /// first show of each records one cache hit.
    @ObservationIgnored private var unshownCachedKeys: Set<String> = []
    /// Changes with each `configure`, so a read of a former session does not
    /// land in the new one.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var cacheWrite: Task<Void, Never>?
    @ObservationIgnored private var cacheIsDirty = false

    public init(now: @escaping @Sendable () -> Date = { Date() }, defaults: UserDefaults = .standard) {
        self.now = now
        self.defaults = defaults
        isEnabled = LinkPreviewPreferences.isOn(in: defaults)
    }

    /// Sets the reader and the folder, and loads the cache file. Call it when
    /// a session starts, before a timeline shows, and with nils on sign-out.
    /// Drops what the store held before, and removes the image files that no
    /// live preview names.
    ///
    /// - Parameters:
    ///   - directory: The store's folder in the session caches, or nil for
    ///     no previews.
    ///   - fetcher: The page reader, or nil for no reads.
    ///   - record: Takes the result of each read, and each cache hit, for
    ///     analytics.
    ///   - report: Takes one line for the log when a read fails. The line
    ///     holds an error domain and code only.
    public func configure(
        directory: URL?,
        fetcher: (any LinkMetadataFetching)?,
        record: @escaping @MainActor (AnalyticsEvent.LinkPreviewResult) -> Void = { _ in },
        report: @escaping @MainActor (String) -> Void = { _ in }
    ) {
        stopReads()
        self.directory = directory
        self.fetcher = fetcher
        self.record = record
        self.report = report
        cacheIsDirty = false
        let file = directory.flatMap { Self.readCache(at: $0.appending(component: Self.cacheFileName)) }
        let date = now()
        // An expired preview stays, so its row has its card in the first
        // layout. The next read on screen replaces it. The file holds at most
        // `capacity` keys.
        entries = file?.entries ?? [:]
        misses = (file?.misses ?? [:]).filter { $0.value > date }
        unshownCachedKeys = Set(entries.keys).union(misses.keys)
        if let directory {
            // The reads write into this folder and never make it: after
            // sign-out removes it, a late read fails and makes nothing again.
            let images = directory.appending(component: Self.imagesFolderName)
            do {
                try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            } catch {
                report("link preview: failed to make the folder: \((error as NSError).domain) \((error as NSError).code)")
            }
            let names = Set(entries.values.flatMap(\.preview.fileNames))
            let cutoff = Date()
            Task.detached(priority: .utility) {
                Self.removeFiles(in: images, except: names, olderThan: cutoff)
            }
        }
        loadWantedLinks()
    }

    /// Reads the Settings switch again. The Settings views call it when the
    /// switch changes. Every row with a preview is measured again.
    public func preferenceDidChange() {
        let isOn = LinkPreviewPreferences.isOn(in: defaults)
        guard isOn != isEnabled else { return }
        isEnabled = isOn
        if !isOn {
            // Off reads no page: the reads in flight and in the queue stop,
            // and none of their results lands.
            stopReads()
        }
        post(Array(entries.keys))
        loadWantedLinks()
    }

    /// Stops the reads in flight and in the queue, and voids their results:
    /// a read that ends later sees a new generation and keeps nothing.
    ///
    /// - Returns: The stopped reads, for `reset()` to wait on.
    @discardableResult
    private func stopReads() -> [Task<Void, Never>] {
        generation += 1
        let stopped = Array(fetches.values)
        stopped.forEach { $0.cancel() }
        fetches = [:]
        return stopped
    }

    /// Stops the reads, drops the previews, and waits for the stopped reads
    /// and the cache write to end. Sign-out calls it before it removes the
    /// session caches, so no late read or write makes the folder again.
    public func reset() async {
        let stopped = stopReads()
        configure(directory: nil, fetcher: nil)
        for read in stopped {
            await read.value
        }
        await waitForCacheWrite()
    }

    /// Reads the links that shown rows want, after the switch goes on or a
    /// new `configure`: a row on screen then does not wait for its next
    /// show.
    private func loadWantedLinks() {
        for (key, wanted) in demand {
            load(wanted.url, key: key)
        }
    }

    // MARK: - Cards

    /// `bundled`, then a fetched card for each of `links` that has a
    /// preview, up to `LinkPreviewLinks.maxLinks` cards in all. No side
    /// effect: the height measure calls it.
    public func cards(adding links: [URL], to bundled: [LinkPreviewCard]) -> [LinkPreviewCard] {
        guard isEnabled, !links.isEmpty, let directory else { return bundled }
        let images = directory.appending(component: Self.imagesFolderName)
        var cards = bundled
        for url in links where cards.count < LinkPreviewLinks.maxLinks {
            guard let key = LinkPreviewLinks.key(for: url), let entry = entries[key] else { continue }
            cards.append(entry.preview.card(for: url, images: images))
        }
        return cards
    }

    // MARK: - Reads

    /// Wants `links` while the calling task runs, and reads each one that the
    /// store has no live answer for. A shown row runs it in its `task`: the
    /// task's cancel, when the row goes, ends the want. A read that waits for
    /// a slot is then dropped. A read that started goes on to its end.
    public func show(_ links: [URL]) async {
        guard !links.isEmpty else { return }
        let keys = want(links)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(24 * 60 * 60))
        }
        release(keys)
    }

    /// Wants `links`, and reads each one that the store has no live answer
    /// for and no read in flight. Does nothing while the switch is off, and
    /// before `configure` gives a reader.
    ///
    /// - Returns: The keys, for `release(_:)`.
    @discardableResult
    func want(_ links: [URL]) -> [String] {
        var keys: [String] = []
        for url in links {
            guard let key = LinkPreviewLinks.key(for: url) else { continue }
            keys.append(key)
            demand[key, default: (url, 0)].count += 1
            load(url, key: key)
        }
        return keys
    }

    /// Ends one want of each of `keys`.
    func release(_ keys: [String]) {
        for key in keys {
            guard let wanted = demand[key] else { continue }
            demand[key] = wanted.count > 1 ? (wanted.url, wanted.count - 1) : nil
        }
    }

    /// The read in flight for `url`, for a test to wait on.
    func fetch(for url: URL) -> Task<Void, Never>? {
        LinkPreviewLinks.key(for: url).flatMap { fetches[$0] }
    }

    private func load(_ url: URL, key: String) {
        guard isEnabled, let fetcher, let directory, fetches[key] == nil else { return }
        let date = now()
        let entryLives = entries[key].map { $0.expires > date } ?? false
        let missLives = misses[key].map { $0 > date } ?? false
        if entryLives || missLives {
            if unshownCachedKeys.remove(key) != nil {
                record(.cacheHit)
            }
            return
        }
        unshownCachedKeys.remove(key)
        let generation = generation
        fetches[key] = Task {
            await self.acquireFetchSlot()
            defer { self.releaseFetchSlot() }
            guard !Task.isCancelled, generation == self.generation, self.isEnabled else { return }
            guard self.demand[key] != nil else {
                // No shown row wants it any more: no read, and no miss.
                self.fetches[key] = nil
                return
            }
            let outcome: Outcome
            do {
                let metadata = try await fetcher.metadata(for: url)
                // Off, sign-out or a new session while the page loaded: no
                // file write.
                guard !Task.isCancelled, generation == self.generation, self.isEnabled else { return }
                if metadata.hasPreview {
                    let images = directory.appending(component: Self.imagesFolderName)
                    outcome = try await .preview(Self.save(metadata, in: images))
                } else {
                    outcome = .noMetadata
                }
            } catch {
                outcome = .failed(error)
            }
            guard generation == self.generation else {
                if case let .preview(preview) = outcome {
                    Self.removeFiles(preview.fileNames, in: directory.appending(component: Self.imagesFolderName))
                }
                return
            }
            self.finish(key: key, outcome: outcome)
        }
    }

    private enum Outcome {
        case preview(FetchedLinkPreview)
        case noMetadata
        case failed(any Error)
    }

    private func finish(key: String, outcome: Outcome) {
        fetches[key] = nil
        let date = now()
        let images = directory?.appending(component: Self.imagesFolderName)
        switch outcome {
        case let .preview(preview):
            let old = entries[key]
            misses[key] = nil
            entries[key] = Entry(preview: preview, expires: date.addingTimeInterval(Self.previewLifetime))
            if let old, let images {
                Self.removeFiles(old.preview.fileNames, in: images)
            }
            record(.ok)
            post([key])
        case .noMetadata:
            misses[key] = date.addingTimeInterval(Self.noMetadataLifetime)
            if let old = entries.removeValue(forKey: key) {
                if let images {
                    Self.removeFiles(old.preview.fileNames, in: images)
                }
                post([key])
            }
            record(.noMetadata)
        case let .failed(error):
            misses[key] = date.addingTimeInterval(Self.errorLifetime)
            record(.error)
            let nsError = error as NSError
            report("link preview: the read failed: \(nsError.domain) \(nsError.code)")
        }
        writeCache()
    }

    private func post(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: [Self.changedKeysKey: keys])
    }

    /// Records `preview` for `url` as a read would, with no file write. For
    /// tests and previews.
    public func remember(_ preview: FetchedLinkPreview, for url: URL) {
        guard let key = LinkPreviewLinks.key(for: url) else { return }
        entries[key] = Entry(preview: preview, expires: now().addingTimeInterval(Self.previewLifetime))
        post([key])
    }

    /// True if a miss of `url` is still live.
    func hasLiveMiss(for url: URL) -> Bool {
        guard let key = LinkPreviewLinks.key(for: url), let expires = misses[key] else { return false }
        return expires > now()
    }
}

// MARK: - Fetch slots and the cache write

extension FetchedLinkPreviewStore {
    private func acquireFetchSlot() async {
        if runningFetches < Self.maxConcurrentFetches {
            runningFetches += 1
            return
        }
        await withCheckedContinuation { waitingFetches.append($0) }
    }

    /// Hands the slot to the first waiting read, or frees it.
    private func releaseFetchSlot() {
        if waitingFetches.isEmpty {
            runningFetches -= 1
        } else {
            waitingFetches.removeFirst().resume()
        }
    }

    /// Writes the live entries to the cache file. One writer: a change
    /// during a write starts one more write after it.
    private func writeCache() {
        guard let directory else { return }
        cacheIsDirty = true
        guard cacheWrite == nil else { return }
        let file = directory.appending(component: Self.cacheFileName)
        cacheWrite = Task {
            while self.cacheIsDirty, self.directory == directory {
                self.cacheIsDirty = false
                if let problem = await Self.write(self.liveCacheFile(), to: file) {
                    self.report("link preview: failed to write the cache: \(problem)")
                }
            }
            self.cacheWrite = nil
            // A change for a new folder came during the last write: it
            // writes now.
            if self.cacheIsDirty {
                self.writeCache()
            }
        }
    }

    /// The entries and the live misses, at most `capacity`: the ones that
    /// expire last.
    func liveCacheFile() -> CacheFile {
        let date = now()
        var liveEntries = entries
        var liveMisses = misses.filter { $0.value > date }
        let count = liveEntries.count + liveMisses.count
        if count > Self.capacity {
            let expiries = (liveEntries.map(\.value.expires) + liveMisses.map(\.value)).sorted(by: >)
            let cutoff = expiries[Self.capacity - 1]
            liveEntries = liveEntries.filter { $0.value.expires >= cutoff }
            liveMisses = liveMisses.filter { $0.value >= cutoff }
        }
        return CacheFile(entries: liveEntries, misses: liveMisses)
    }

    /// Waits for the cache write in flight. After `configure`, no new write
    /// starts for the former file.
    public func waitForCacheWrite() async {
        while let write = cacheWrite {
            await write.value
        }
    }
}

// MARK: - Files

extension FetchedLinkPreviewStore {
    struct Entry: Codable, Equatable {
        let preview: FetchedLinkPreview
        let expires: Date
    }

    struct CacheFile: Codable, Equatable {
        var version = 1
        var entries: [String: Entry]
        var misses: [String: Date]
    }

    nonisolated static func readCache(at url: URL) -> CacheFile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CacheFile.self, from: data)
    }

    /// - Returns: nil, or what went wrong, safe for the log.
    private nonisolated static func write(_ file: CacheFile, to url: URL) async -> String? {
        do {
            try JSONEncoder().encode(file).write(to: url, options: .atomic)
            return nil
        } catch {
            let nsError = error as NSError
            return "\(nsError.domain) \(nsError.code)"
        }
    }

    /// Writes the image and the icon of `metadata` to `images`, off the main
    /// actor. `configure` makes the folder; this write never does, so a read
    /// that ends after sign-out fails and leaves nothing.
    ///
    /// - Throws: the error of a failed write. Then the read counts as failed.
    private nonisolated static func save(_ metadata: FetchedLinkMetadata, in images: URL) async throws -> FetchedLinkPreview {
        func store(_ picture: LinkPreviewPicture?) throws -> FetchedLinkPreview.Picture? {
            guard let picture else { return nil }
            let name = "\(UUID().uuidString.lowercased()).\(picture.fileExtension)"
            try picture.data.write(to: images.appending(component: name), options: .atomic)
            return FetchedLinkPreview.Picture(fileName: name, width: picture.pixelWidth, height: picture.pixelHeight)
        }
        return try FetchedLinkPreview(title: metadata.title, image: store(metadata.image), icon: store(metadata.icon))
    }

    private nonisolated static func removeFiles(_ names: [String], in images: URL) {
        guard !names.isEmpty else { return }
        Task.detached(priority: .utility) {
            for name in names {
                try? FileManager.default.removeItem(at: images.appending(component: name))
            }
        }
    }

    /// Removes the files of `images` that `names` does not hold and that
    /// are older than `cutoff`: the images of previews that expired or left
    /// the cache file. A read of this session writes a newer file.
    nonisolated static func removeFiles(in images: URL, except names: Set<String>, olderThan cutoff: Date) {
        let key = URLResourceKey.contentModificationDateKey
        guard let files = try? FileManager.default.contentsOfDirectory(at: images, includingPropertiesForKeys: [key]) else { return }
        for file in files where !names.contains(file.lastPathComponent) {
            guard let modified = try? file.resourceValues(forKeys: [key]).contentModificationDate, modified < cutoff else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
