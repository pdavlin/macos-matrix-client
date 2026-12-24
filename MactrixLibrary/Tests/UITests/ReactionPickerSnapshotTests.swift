import AppKit
import Models
import SnapshotTesting
import SwiftUI
import Testing
@testable import UI

/// Snapshots for the reaction picker popover (MATRIX-111, M2-B4).
///
/// The test renders the real picker content with the bundled emoji list,
/// a recent-emoji row, and a prepared query. The popover chrome is the
/// system's and is not part of the image.
@MainActor
struct ReactionPickerSnapshotTests {
    private let recents = ["😂", "🔥", "👀", "🙏", "🎉"]

    private func host(query: String) -> NSViewController {
        let picker = ReactionPickerView(catalog: .bundled, recents: recents, query: query) { _ in }
        let controller = NSHostingController(rootView: picker)
        controller.view.frame.size = controller.view.fittingSize
        // Pin the appearance so the snapshot does not flip with light/dark mode.
        controller.view.appearance = NSAppearance(named: .aqua)
        return controller
    }

    /// Recents on top, then "thumbs": 👍 and 👎, the first one selected, and
    /// its name on the bottom line.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func recentsAndASearchResult() {
        assertTextFieldSnapshot(of: host(query: "thumbs"), as: .scaledImage)
    }
}

/// MATRIX-155: the picker with the image pack of the chat's workspace. The
/// loader holds one solid-color square per URL in its cache, so the cells
/// draw without a network. Local gate only, as the other snapshots.
@MainActor
struct ReactionPickerImagePackSnapshotTests {
    /// Serves a solid-color square for each pack image, from the cache.
    private struct SquareLoader: ImageLoader {
        static let colors: [NSColor] = [.stubTeal, .stubOrange, .stubPurple, .stubGreen, .stubPink, .stubBlue]

        func cachedImage(matrixUrl: String) -> Image? {
            guard let number = matrixUrl.split(separator: "/").last.flatMap({ Int($0) }) else { return nil }
            let color = Self.colors[number % Self.colors.count]
            return Image(nsImage: StubImage.make(color, side: 32))
        }

        func loadImage(matrixUrl: String, size _: CGSize?) async throws -> Image? {
            cachedImage(matrixUrl: matrixUrl)
        }
    }

    private static let shortcodes = [
        "acme", "blobwave", "cool-doge", "dancing_parrot", "fine", "lgtm", "meow_party", "nyan",
        "parrot_wave", "party_parrot", "shipit", "this-is-fine",
    ]

    private static let pack = ImagePack(
        key: "acme",
        displayName: "Acme emojis",
        emoji: shortcodes.enumerated().map { ImagePackEmoji(shortcode: $0.element, url: "mxc://example.org/\($0.offset)") }
    )

    private func host(query: String, refresh: ImagePackRefreshControl? = nil) -> NSViewController {
        let picker = ReactionPickerView(
            catalog: .bundled,
            recents: ["😂", "🔥", "mxc://example.org/3", "👀"],
            packs: [Self.pack],
            imageLoader: SquareLoader(),
            packRefresh: refresh,
            query: query
        ) { _ in }
        let controller = NSHostingController(rootView: picker)
        controller.view.frame.size = controller.view.fittingSize
        controller.view.appearance = NSAppearance(named: .aqua)
        return controller
    }

    /// Recents (without the custom key), then the "Acme emojis" section with
    /// twelve image cells, the first one selected, then the Unicode
    /// categories. The bottom line shows the image and its shortcode.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func packSectionBeforeTheUnicodeCategories() {
        assertTextFieldSnapshot(of: host(query: ""), as: .scaledImage)
    }

    /// "parrot": the Unicode parrot first, then the pack's three matches
    /// under the pack's title.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func searchFindsPackEmojiByShortcode() {
        assertTextFieldSnapshot(of: host(query: "parrot"), as: .scaledImage)
    }

    /// MATRIX-161: the pack section's header with the refresh button at its
    /// trailing edge, idle: the title, then the button, no text.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func packHeaderWithTheRefreshButtonIdle() {
        let control = ImagePackRefreshControl(status: nil) {}
        assertTextFieldSnapshot(of: host(query: "", refresh: control), as: .scaledImage)
    }

    /// During a refresh: "Refreshing…" beside the dimmed button.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func packHeaderWithTheRefreshButtonBusy() {
        let control = ImagePackRefreshControl(status: .busy) {}
        assertTextFieldSnapshot(of: host(query: "", refresh: control), as: .scaledImage)
    }

    /// After a refresh: the emoji count beside the button.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func packHeaderWithTheRefreshResult() {
        let control = ImagePackRefreshControl(status: .loaded(emojiCount: 12)) {}
        assertTextFieldSnapshot(of: host(query: "", refresh: control), as: .scaledImage)
    }

    @Test func theRefreshTextFollowsTheStatus() {
        #expect(ImagePackRefreshButton.statusText(nil) == nil)
        #expect(ImagePackRefreshButton.statusText(.busy) == "Refreshing…")
        #expect(ImagePackRefreshButton.statusText(.loaded(emojiCount: 1204)) == "1204 emoji")
        #expect(ImagePackRefreshButton.statusText(.failed) == "Refresh failed")
    }

    @Test func onlyThePackSectionsAreMarkedForTheRefreshButton() {
        let sections = [ImagePackSection(pack: Self.pack)]
        let whole = EmojiPickerContent(catalog: .bundled, packs: sections, query: "")
        #expect(whole.sections.map(\.isImagePack).prefix(2) == [true, false])
        #expect(whole.sections.filter(\.isImagePack).count == 1)

        let search = EmojiPickerContent(catalog: .bundled, packs: sections, query: "parrot")
        #expect(search.sections.map(\.isImagePack) == [false, true])
    }

    @Test func theRecentRowLeavesOutACustomKey() {
        let picker = ReactionPickerView(
            catalog: .bundled,
            recents: ["😂", "mxc://example.org/3", "😂", "", "👀"]
        ) { _ in }
        #expect(picker.recentRow(columns: ReactionPickerMetrics.fixed.columns).map(\.value) == ["😂", "👀"])
    }

    @Test func aPickOfAPackEmojiGivesItsImageURL() throws {
        var picked: [String] = []
        let picker = ReactionPickerView(
            catalog: EmojiCatalog(categories: []),
            recents: [],
            packs: [Self.pack],
            query: "shipit",
            onClose: {},
            onPick: { picked.append($0) }
        )
        let entry = try #require(picker.gridContent.entries.first)
        #expect(entry.name == "shipit")

        picker.pick(entry)

        #expect(picked == ["mxc://example.org/10"])
    }
}

/// MATRIX-234: the composer's emoji button shows the same picker. Its pick
/// keeps a custom emoji's shortcode, so the composer can put in the
/// `:name:` token of the ":" completion list.
@MainActor
struct ComposerEmojiPickerTests {
    /// Two shortcodes with one image, as a Slack alias imports.
    private static let pack = ImagePack(key: "acme", displayName: "Acme emojis", emoji: [
        ImagePackEmoji(shortcode: "shipit", url: "mxc://example.org/ship"),
        ImagePackEmoji(shortcode: "squirrel", url: "mxc://example.org/ship"),
    ])

    private func picker(
        onClose: @escaping @MainActor () -> Void = {},
        onPick: @escaping @MainActor (ComposerEmojiPick) -> Void
    ) -> ReactionPickerView {
        ReactionPickerView.composer(
            catalog: .bundled,
            recents: [],
            packs: [Self.pack],
            onClose: onClose,
            onPick: onPick
        )
    }

    @Test func aPickOfAPackEmojiKeepsItsShortcode() throws {
        var picked: [ComposerEmojiPick] = []
        let picker = picker { picked.append($0) }
        let squirrel = try #require(picker.gridContent.entries.first { $0.name == "squirrel" })

        picker.pick(squirrel)

        #expect(picked == [.custom(ImagePackEmoji(shortcode: "squirrel", url: "mxc://example.org/ship"))])
    }

    @Test func aPickOfAUnicodeEmojiGivesTheEmoji() throws {
        var calls: [String] = []
        let picker = picker(onClose: { calls.append("close") }, onPick: { calls.append("pick \($0.key)") })
        let thumbsUp = try #require(EmojiCatalog.bundled.entry(for: "👍"))

        picker.pick(thumbsUp)

        #expect(calls == ["pick 👍", "close"])
    }

    @Test func theComposerPickerHasTheReactionPickerContent() {
        let composer = picker { _ in }
        let reaction = ReactionPickerView(catalog: .bundled, recents: [], packs: [Self.pack]) { _ in }
        #expect(composer.gridContent.entries.map(\.id) == reaction.gridContent.entries.map(\.id))
    }
}

/// The bundled emoji list that `scripts/generate-emoji-data.py` writes.
struct BundledEmojiCatalogTests {
    private let catalog = EmojiCatalog.bundled

    @Test func holdsTheNineUnicodeGroups() {
        #expect(catalog.categories.map(\.name) == [
            "Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink",
            "Travel & Places", "Activities", "Objects", "Symbols", "Flags",
        ])
        #expect(catalog.entries.count == 1898)
    }

    @Test func holdsNoSkinToneVariants() {
        let skinTones: ClosedRange<UInt32> = 0x1F3FB ... 0x1F3FF
        let toned = catalog.entries.filter { entry in
            entry.value.unicodeScalars.contains { skinTones.contains($0.value) }
        }
        #expect(toned.isEmpty)
    }

    @Test func holdsEachEmojiOnce() {
        #expect(Set(catalog.entries.map(\.value)).count == catalog.entries.count)
    }

    @Test func thumbsFindsThumbsUpFirst() {
        #expect(catalog.search("thumbs").map(\.value).prefix(2) == ["👍", "👎"])
        #expect(catalog.search("THUMBS UP").first?.value == "👍")
        #expect(catalog.entry(for: "🎉")?.name == "party popper")
    }
}

/// MATRIX-138: the Mac timeline closes the picker through `onClose`, because
/// SwiftUI's `dismiss` has no presentation to end in an AppKit popover.
@MainActor
struct ReactionPickerCloseTests {
    @Test func aPickCallsOnPickThenOnClose() {
        var calls: [String] = []
        let picker = ReactionPickerView(
            catalog: EmojiCatalog(categories: []),
            recents: [],
            onClose: { calls.append("close") },
            onPick: { calls.append("pick \($0)") }
        )

        picker.pick(EmojiCatalog.Entry(value: "👍", name: "thumbs up", group: "", subgroup: ""))

        #expect(calls == ["pick 👍", "close"])
    }

    @Test func closeCallsOnClose() {
        var closed = 0
        let picker = ReactionPickerView(
            catalog: EmojiCatalog(categories: []),
            recents: [],
            onClose: { closed += 1 },
            onPick: { _ in }
        )

        picker.close()

        #expect(closed == 1)
    }
}
