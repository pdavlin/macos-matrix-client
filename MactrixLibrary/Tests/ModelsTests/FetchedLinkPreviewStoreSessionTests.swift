import Foundation
@testable import Models
import Testing

/// MATRIX-341: the store across sessions, sign-out and the switch: no read
/// of a former session, of a signed-out one or with the switch off lands.
extension FetchedLinkPreviewStoreTests {
    @Test func aReadOfANewSessionIsWrittenWhileTheFormerWriteRuns() async throws {
        let store = store()
        configure(store, FakeFetcher(answer: Self.page()))
        try await read(store, url("first"))
        // The write of the first session can still run.
        let second = directory.appending(component: "second")
        store.configure(directory: second, fetcher: FakeFetcher(answer: Self.page()))
        let url = try url("second")
        await read(store, url)
        await store.waitForCacheWrite()
        let file = try #require(FetchedLinkPreviewStore.readCache(at: second.appending(component: FetchedLinkPreviewStore.cacheFileName)))
        #expect(try file.entries.keys.contains(#require(LinkPreviewLinks.key(for: url))))
    }

    @Test func configureDropsTheFormerSession() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page())
        fetcher.holds = true
        configure(store, fetcher)
        let url = try url()
        let keys = store.want([url])
        let fetch = try #require(store.fetch(for: url))
        while fetcher.heldCount < 1 {
            await Task.yield()
        }
        store.configure(directory: nil, fetcher: nil)
        fetcher.releaseAll()
        await fetch.value
        store.release(keys)
        #expect(store.cards(adding: [url], to: []).isEmpty)
    }

    @Test func resetWaitsForTheReadsAndALateReadMakesNoFolder() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page())
        fetcher.holds = true
        configure(store, fetcher)
        let url = try url()
        let keys = store.want([url])
        while fetcher.heldCount < 1 {
            await Task.yield()
        }
        let reset = Task { await store.reset() }
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        // The read holds the reset.
        #expect(fetcher.heldCount == 1)
        // Sign-out removes the caches while the page still loads.
        try FileManager.default.removeItem(at: directory)
        fetcher.releaseAll()
        await reset.value
        store.release(keys)
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    @Test func offStopsTheRunningAndTheWaitingReads() async throws {
        let store = store()
        let fetcher = FakeFetcher(answer: Self.page())
        fetcher.holds = true
        let observed = Observed()
        configure(store, fetcher, observed: observed)
        defer { observed.stop() }
        let urls = try (0 ..< 5).map { try url("story\($0)") }
        let keys = store.want(urls)
        let reads = urls.compactMap { store.fetch(for: $0) }
        while fetcher.heldCount < FetchedLinkPreviewStore.maxConcurrentFetches {
            await Task.yield()
        }

        defaults.set(false, forKey: LinkPreviewPreferences.storageKey)
        store.preferenceDidChange()
        #expect(urls.allSatisfy { store.fetch(for: $0) == nil })
        fetcher.releaseAll()
        for read in reads {
            await read.value
        }
        store.release(keys)

        // The waiting read never ran, and the running ones kept nothing.
        #expect(fetcher.calls == Array(urls.prefix(FetchedLinkPreviewStore.maxConcurrentFetches)))
        #expect(store.entries.isEmpty)
        #expect(urls.allSatisfy { !store.hasLiveMiss(for: $0) })
        #expect(observed.results.isEmpty)
        let images = directory.appending(component: FetchedLinkPreviewStore.imagesFolderName)
        #expect(try FileManager.default.contentsOfDirectory(atPath: images.path(percentEncoded: false)).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appending(component: FetchedLinkPreviewStore.cacheFileName).path()))
    }
}
