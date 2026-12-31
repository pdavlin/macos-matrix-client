import CoreGraphics
import Foundation
import ImageIO
@testable import Models
import Testing

/// A clock a test moves by hand.
final class StoreClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date {
        lock.withLock { date }
    }

    func advance(by interval: TimeInterval) {
        lock.withLock { date += interval }
    }
}

/// A page reader that counts its calls, gives a fixed answer, and can hold
/// each call until the test releases it. No request.
@MainActor
final class FakeFetcher: LinkMetadataFetching {
    var answer: (URL) throws -> FetchedLinkMetadata
    var holds = false
    private(set) var calls: [URL] = []
    private(set) var running = 0
    private(set) var maxRunning = 0
    private var held: [CheckedContinuation<Void, Never>] = []

    init(answer: @escaping (URL) throws -> FetchedLinkMetadata) {
        self.answer = answer
    }

    var heldCount: Int {
        held.count
    }

    func metadata(for url: URL) async throws -> FetchedLinkMetadata {
        calls.append(url)
        running += 1
        maxRunning = max(maxRunning, running)
        defer { running -= 1 }
        if holds {
            await withCheckedContinuation { held.append($0) }
        }
        return try answer(url)
    }

    func releaseAll() {
        let waiting = held
        held = []
        waiting.forEach { $0.resume() }
    }
}

/// What the store records for analytics and posts.
@MainActor
final class Observed {
    var results: [AnalyticsEvent.LinkPreviewResult] = []
    var posts: [[String]] = []
    private var observer: (any NSObjectProtocol)?

    func watch(_ store: FetchedLinkPreviewStore) {
        observer = NotificationCenter.default.addObserver(
            forName: FetchedLinkPreviewStore.didChange,
            object: store,
            queue: nil
        ) { [weak self] notification in
            let keys = notification.userInfo?[FetchedLinkPreviewStore.changedKeysKey] as? [String] ?? []
            MainActor.assumeIsolated { self?.posts.append(keys) }
        }
    }

    func stop() {
        observer.map(NotificationCenter.default.removeObserver)
    }
}

struct PageError: Error {}

/// MATRIX-341: the store of the fetched link previews, with a fake reader,
/// a test clock and a temporary folder. No test makes a request.
@MainActor
struct FetchedLinkPreviewStoreTests {
    let clock = StoreClock()
    let defaults: UserDefaults
    let directory = FileManager.default.temporaryDirectory
        .appending(component: "FetchedLinkPreviewStoreTests-\(UUID().uuidString)")

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "FetchedLinkPreviewStoreTests-\(UUID().uuidString)"))
    }

    func store() -> FetchedLinkPreviewStore {
        let clock = clock
        return FetchedLinkPreviewStore(now: { clock.now }, defaults: defaults)
    }

    func configure(_ store: FetchedLinkPreviewStore, _ fetcher: FakeFetcher, observed: Observed? = nil) {
        store.configure(directory: directory, fetcher: fetcher, record: { observed?.results.append($0) })
        observed?.watch(store)
    }

    func url(_ path: String = "story") throws -> URL {
        try #require(URL(string: "https://news.example.com/\(path)"))
    }

    /// A 300 by 150 px JPEG picture.
    static func picture() throws -> LinkPreviewPicture {
        try #require(LinkPreviewPictureTests.picture(width: 300, height: 150, alpha: false))
    }

    static func page(
        title: String? = "The library opens",
        image: Bool = true,
        icon: Bool = false
    ) -> (URL) throws -> FetchedLinkMetadata {
        { _ in
            try FetchedLinkMetadata(title: title, image: image ? picture() : nil, icon: icon ? picture() : nil)
        }
    }

    /// Wants `url` and waits for its read.
    func read(_ store: FetchedLinkPreviewStore, _ url: URL) async {
        let keys = store.want([url])
        await store.fetch(for: url)?.value
        store.release(keys)
    }

    // MARK: Reads

    @Test func aReadGivesACardWithTheImageFileAndItsSize() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page())
        let observed = Observed()
        configure(store, fetcher, observed: observed)
        defer { observed.stop() }
        let url = try url()

        #expect(store.cards(adding: [url], to: []).isEmpty)
        await read(store, url)

        let card = try #require(store.cards(adding: [url], to: []).first)
        #expect(card.url == url)
        #expect(card.title == "The library opens")
        #expect(card.summary == nil)
        #expect(card.siteLabel == "news.example.com")
        #expect(card.icon == nil)
        let image = try #require(card.image)
        #expect(image.width == 300)
        #expect(image.height == 150)
        guard case let .file(file) = image.source else {
            Issue.record("the image is no file")
            return
        }
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        #expect(file.deletingLastPathComponent().lastPathComponent == "Images")
        #expect(observed.results == [.ok])
        #expect(try observed.posts == [[#require(LinkPreviewLinks.key(for: url))]])
    }

    @Test func aPageWithNoImageGivesItsIcon() async throws {
        let store = store()
        configure(store, FakeFetcher(answer: Self.page(image: false, icon: true)))
        let url = try url()
        await read(store, url)
        let card = try #require(store.cards(adding: [url], to: []).first)
        #expect(card.image == nil)
        #expect(card.icon?.width == 300)
    }

    @Test func aPageWithNoTitleAndNoImageIsNoMetadataForADay() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page(title: "  ", image: false, icon: true))
        let observed = Observed()
        configure(store, fetcher, observed: observed)
        defer { observed.stop() }
        let url = try url()

        await read(store, url)
        #expect(store.cards(adding: [url], to: []).isEmpty)
        #expect(store.hasLiveMiss(for: url))
        #expect(observed.results == [.noMetadata])
        #expect(observed.posts.isEmpty)

        clock.advance(by: FetchedLinkPreviewStore.noMetadataLifetime - 1)
        await read(store, url)
        #expect(fetcher.calls.count == 1)
        clock.advance(by: 2)
        await read(store, url)
        #expect(fetcher.calls.count == 2)
    }

    @Test func aFailedReadIsKeptForTenMinutes() async throws {
        let store = store()
        let fetcher = FakeFetcher { _ in throw PageError() }
        let observed = Observed()
        configure(store, fetcher, observed: observed)
        let url = try url()

        await read(store, url)
        #expect(store.hasLiveMiss(for: url))
        #expect(observed.results == [.error])
        clock.advance(by: FetchedLinkPreviewStore.errorLifetime - 1)
        await read(store, url)
        #expect(fetcher.calls.count == 1)
        clock.advance(by: 2)
        await read(store, url)
        #expect(fetcher.calls.count == 2)
    }

    @Test func aPreviewLivesSevenDaysAndShowsUntilANewReadReplacesIt() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page())
        let observed = Observed()
        configure(store, fetcher, observed: observed)
        defer { observed.stop() }
        let url = try url()
        await read(store, url)

        clock.advance(by: FetchedLinkPreviewStore.previewLifetime - 1)
        await read(store, url)
        #expect(fetcher.calls.count == 1)

        // Past its time, the preview still shows, and a failed read keeps it.
        clock.advance(by: 2)
        fetcher.answer = { _ in throw PageError() }
        #expect(store.cards(adding: [url], to: []).count == 1)
        await read(store, url)
        #expect(fetcher.calls.count == 2)
        #expect(store.cards(adding: [url], to: []).count == 1)

        // A page with nothing now takes the card away, and posts.
        clock.advance(by: FetchedLinkPreviewStore.errorLifetime + 1)
        fetcher.answer = Self.page(title: nil, image: false)
        await read(store, url)
        #expect(store.cards(adding: [url], to: []).isEmpty)
        #expect(observed.posts.count == 2)
    }

    @Test func oneReadPerLinkAtATime() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page())
        fetcher.holds = true
        configure(store, fetcher)
        let url = try url()

        let first = store.want([url])
        let second = store.want([url, url])
        let fetch = try #require(store.fetch(for: url))
        while fetcher.heldCount < 1 {
            await Task.yield()
        }
        #expect(fetcher.calls.count == 1)
        fetcher.releaseAll()
        await fetch.value
        store.release(first)
        store.release(second)
        #expect(fetcher.calls.count == 1)
    }

    @Test func atMostFourReadsRunAtOnce() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page())
        fetcher.holds = true
        configure(store, fetcher)
        let urls = try (0 ..< 7).map { try url("story\($0)") }

        let keys = store.want(urls)
        let fetches = urls.compactMap { store.fetch(for: $0) }
        #expect(fetches.count == 7)
        while fetcher.heldCount < FetchedLinkPreviewStore.maxConcurrentFetches {
            await Task.yield()
        }
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        #expect(fetcher.calls.count == FetchedLinkPreviewStore.maxConcurrentFetches)

        while fetcher.calls.count < 7 || fetcher.heldCount > 0 {
            fetcher.releaseAll()
            await Task.yield()
        }
        for fetch in fetches {
            await fetch.value
        }
        store.release(keys)
        #expect(fetcher.calls.count == 7)
        #expect(fetcher.maxRunning == FetchedLinkPreviewStore.maxConcurrentFetches)
    }

    @Test func aWaitingReadThatNoRowWantsDoesNotRun() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page())
        fetcher.holds = true
        let observed = Observed()
        configure(store, fetcher, observed: observed)
        let shown = try (0 ..< 4).map { try url("shown\($0)") }
        let gone = try url("scrolled-past")

        let shownKeys = store.want(shown)
        let goneKeys = store.want([gone])
        let goneFetch = try #require(store.fetch(for: gone))
        while fetcher.heldCount < 4 {
            await Task.yield()
        }
        // The row of the fifth link leaves while its read waits.
        store.release(goneKeys)
        while fetcher.heldCount > 0 {
            fetcher.releaseAll()
            await Task.yield()
        }
        await goneFetch.value
        store.release(shownKeys)

        #expect(!fetcher.calls.contains(gone))
        #expect(!store.hasLiveMiss(for: gone))
        #expect(observed.results.count == 4)
        // A later show reads it.
        fetcher.holds = false
        await read(store, gone)
        #expect(fetcher.calls.contains(gone))
    }

    @Test func showWantsTheLinksUntilItsTaskEnds() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page())
        configure(store, fetcher)
        let url = try url()

        let row = Task { await store.show([url]) }
        while store.cards(adding: [url], to: []).isEmpty {
            await Task.yield()
        }
        row.cancel()
        await row.value
        #expect(fetcher.calls == [url])
    }

    // MARK: Cards

    @Test func theFetchedCardsFollowTheBundledOnesUpToThree() throws {
        let store = store()
        store.configure(directory: directory, fetcher: nil)
        let urls = try (0 ..< 3).map { try url("story\($0)") }
        for url in urls {
            store.remember(FetchedLinkPreview(title: url.lastPathComponent, image: nil, icon: nil), for: url)
        }
        let bundled = try LinkPreviewCard(
            url: #require(URL(string: "https://other.example.com/a")),
            siteName: "Other",
            title: "Bundled",
            summary: nil,
            image: nil
        )
        #expect(store.cards(adding: urls, to: []).map(\.title) == ["story0", "story1", "story2"])
        #expect(store.cards(adding: urls, to: [bundled]).map(\.title) == ["Bundled", "story0", "story1"])
    }

    @Test func noCardsAndNoReadsBeforeConfigure() async throws {
        let store = store()
        let url = try url()
        store.remember(FetchedLinkPreview(title: "T", image: nil, icon: nil), for: url)
        #expect(store.cards(adding: [url], to: []).isEmpty)
        store.want([url])
        #expect(store.fetch(for: url) == nil)

        // The row is still on screen when the session starts.
        let fetcher = FakeFetcher(answer: Self.page())
        configure(store, fetcher)
        await store.fetch(for: url)?.value
        #expect(fetcher.calls == [url])
    }
}

/// The setting, the cache file and the rows, apart from the struct body.
extension FetchedLinkPreviewStoreTests {
    // MARK: Setting

    @Test func offInSettingsReadsNothingAndShowsNothing() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page())
        let observed = Observed()
        configure(store, fetcher, observed: observed)
        defer { observed.stop() }
        let shown = try url("shown")
        await read(store, shown)
        #expect(store.cards(adding: [shown], to: []).count == 1)

        defaults.set(false, forKey: LinkPreviewPreferences.storageKey)
        store.preferenceDidChange()
        #expect(!store.isEnabled)
        #expect(store.cards(adding: [shown], to: []).isEmpty)
        let key = try #require(LinkPreviewLinks.key(for: shown))
        #expect(observed.posts.last == [key])

        let other = try url("other")
        store.want([other])
        #expect(store.fetch(for: other) == nil)
        #expect(fetcher.calls == [shown])

        defaults.set(true, forKey: LinkPreviewPreferences.storageKey)
        store.preferenceDidChange()
        #expect(store.cards(adding: [shown], to: []).count == 1)
        // A row on screen that wanted a link while the switch was off gets
        // its read now, not at its next show.
        await store.fetch(for: other)?.value
        #expect(fetcher.calls == [shown, other])
        #expect(store.cards(adding: [other], to: []).count == 1)
    }

    @Test func theSwitchIsOnByDefault() throws {
        let fresh = try #require(UserDefaults(suiteName: "FetchedLinkPreviewStoreTests-\(UUID().uuidString)"))
        #expect(LinkPreviewPreferences.isOn(in: fresh))
        #expect(FetchedLinkPreviewStore(defaults: fresh).isEnabled)
    }

    // MARK: Cache file

    @Test func theCacheFileGivesTheCardAtOnceInANewStoreAndOneCacheHit() async throws {
        let first = store()
        configure(first, FakeFetcher(answer: Self.page()))
        let url = try url()
        await read(first, url)
        await first.waitForCacheWrite()
        let card = try #require(first.cards(adding: [url], to: []).first)

        let second = store()
        let fetcher = FakeFetcher(answer: Self.page())
        let observed = Observed()
        configure(second, fetcher, observed: observed)
        #expect(second.cards(adding: [url], to: []) == [card])
        await read(second, url)
        await read(second, url)
        #expect(fetcher.calls.isEmpty)
        #expect(observed.results == [.cacheHit])
    }

    @Test func theCacheFileKeepsExpiredPreviewsAndLiveMissesAndRemovesStrayFiles() async throws {
        let first = store()
        let fetcher = FakeFetcher(answer: Self.page())
        configure(first, fetcher)
        let old = try url("old")
        await read(first, old)
        clock.advance(by: FetchedLinkPreviewStore.previewLifetime - FetchedLinkPreviewStore.noMetadataLifetime / 2)
        fetcher.answer = Self.page(title: nil, image: false)
        let empty = try url("empty")
        await read(first, empty)
        await first.waitForCacheWrite()
        // A launch while the miss lives keeps it.
        let early = store()
        configure(early, FakeFetcher(answer: Self.page()))
        #expect(early.hasLiveMiss(for: empty))
        let stray = directory.appending(components: FetchedLinkPreviewStore.imagesFolderName, "stray.jpg")
        try Data([1, 2, 3]).write(to: stray)

        // A launch after both expired: the preview still gives its card in
        // the first layout, with its image file, and the next read on
        // screen replaces it. The expired miss is gone.
        clock.advance(by: FetchedLinkPreviewStore.noMetadataLifetime)
        let second = store()
        let secondFetcher = FakeFetcher(answer: Self.page(title: "The library opens again"))
        secondFetcher.holds = true
        configure(second, secondFetcher)
        let card = try #require(second.cards(adding: [old], to: []).first)
        #expect(card.title == "The library opens")
        #expect(!second.hasLiveMiss(for: empty))
        guard case let .file(file)? = card.image?.source else {
            Issue.record("the image is no file")
            return
        }
        let keys = second.want([old])
        let reread = try #require(second.fetch(for: old))
        while secondFetcher.heldCount < 1 {
            await Task.yield()
        }
        #expect(second.cards(adding: [old], to: []).first?.title == "The library opens")
        secondFetcher.releaseAll()
        await reread.value
        second.release(keys)
        #expect(second.cards(adding: [old], to: []).first?.title == "The library opens again")

        // The launch removed the stray file, and the new read the old image.
        var removed = false
        for _ in 0 ..< 200 where !removed {
            removed = !FileManager.default.fileExists(atPath: stray.path(percentEncoded: false))
                && !FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(removed)
    }
}
