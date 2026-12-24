import Foundation
import Models
import OSLog
import SwiftUI

public extension EmojiCatalog {
    /// The emoji list bundled in the UI target (`Resources/Emoji.txt`, Emoji
    /// 15.1). Parsed once, on first use. If the file is missing the catalog
    /// is empty and the picker shows only the recent emoji.
    static let bundled: EmojiCatalog = {
        guard let url = Bundle.module.url(forResource: "Emoji", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            Logger.viewCycle.error("reaction picker: the bundled emoji list is missing")
            return EmojiCatalog(categories: [])
        }
        return EmojiCatalog.parse(text)
    }()
}

/// The reaction picker popover (MATRIX-111, M2-B4, D-3).
///
/// From the top: the account's recent emoji, a search field, a grid of every
/// emoji by category, and a line with the name of the selected emoji. On
/// the Mac the search field has focus when the picker opens
/// (`focusesSearchAtOpen`). Arrow keys move the
/// selection in the grid, Return picks the selection (the first match after
/// a search), and Esc closes the picker. A pick calls `onPick` and closes
/// the picker.
///
/// The picker closes through `onClose` when the host gives one, else
/// through SwiftUI's `dismiss`. The Mac timeline shows the picker in an
/// AppKit `NSPopover` (MATRIX-138), where `dismiss` has no presentation to
/// end, so it passes `onClose` to close the popover.
///
/// In a chat of a workspace that has an image pack (MATRIX-155), the grid
/// starts with the pack's custom emoji, drawn as images. The search also
/// searches their shortcodes, and the arrow keys cross the pack's section as
/// any other. A pick gives `onPick` the emoji's `mxc://` URI.
///
/// The header of the first pack section holds the "Refresh Custom Emoji"
/// button (MATRIX-161) when the host gives a `packRefresh`: the button, and
/// beside it "Refreshing…" or the outcome of the last refresh.
///
/// The picker offers the default (yellow) emoji only; skin tones are not in
/// M2. The search and the arrow-key rules live in `Models.EmojiCatalog` and
/// `Models.EmojiPickerContent`.
///
/// The composer's emoji button shows the same picker (MATRIX-234), made with
/// `composer(catalog:recents:packs:imageLoader:packRefresh:layout:onClose:onPick:)`.
/// Its pick is a `Models.ComposerEmojiPick`, which keeps a custom emoji's
/// shortcode: two shortcodes can share one image URL.
///
/// `layout` sets the size (MATRIX-327). The Mac popover uses `.fixed`, the
/// default. The iOS sheet uses `.fill`: the picker fills the sheet, with
/// cells of at least 44 pt and a column count from the width. The recents
/// row, the grid, and the arrow keys use the column count of the layout.
///
/// Usage:
/// ```swift
/// .popover(isPresented: $isPicking) {
///     ReactionPickerView(catalog: .bundled, recents: store.emojis) { emoji in
///         toggleReaction(key: emoji)
///     }
/// }
/// ```
public struct ReactionPickerView: View {
    static let footerEmojiFontSize: CGFloat = 18
    static let padding: CGFloat = 10
    static let gridHeight: CGFloat = 256
    static let cornerRadius: CGFloat = 6

    /// Whether the search field takes the focus when the picker opens. On
    /// the Mac it does, so the keys work at once. On iOS the picker is a
    /// sheet (MATRIX-249), and the keyboard would cover its grid: a tap on
    /// the field starts a search.
    #if os(macOS)
        static let focusesSearchAtOpen = true
    #else
        static let focusesSearchAtOpen = false
    #endif

    /// The width of the `.fixed` picker: the grid and its padding.
    public static var width: CGFloat {
        let metrics = ReactionPickerMetrics.fixed
        return CGFloat(metrics.columns) * metrics.cellSize + 2 * padding
    }

    let catalog: EmojiCatalog
    let recents: [String]
    /// The chat's image packs as grid sections, made once per `init`.
    let packs: [ImagePackSection]
    let imageLoader: ImageLoader?
    let packRefresh: ImagePackRefreshControl?
    let layout: Layout
    /// Gets the picked cell. The reaction init passes on its value.
    let onPick: @MainActor (EmojiCatalog.Entry) -> Void
    let onClose: (@MainActor () -> Void)?

    @State var query: String
    /// The arrowed grid index. Nil means the first entry.
    @State var selection: Int?
    /// The emoji under the pointer, for the highlight and the name line.
    @State var hovered: EmojiCatalog.Entry?
    @FocusState var isSearchFocused: Bool
    @Environment(\.dismiss) private var dismiss

    /// - Parameters:
    ///   - catalog: Every emoji, usually `EmojiCatalog.bundled`.
    ///   - recents: The account's recent emoji, most recent first. The top
    ///     row shows as many as fit.
    ///   - packs: The custom emoji of the chat's workspace (MATRIX-155). Each
    ///     pack is a section after the recent emoji and before the Unicode
    ///     categories. A pick sends the emoji's `mxc://` URI. Empty shows no
    ///     section.
    ///   - imageLoader: Loads the images of `packs`.
    ///   - packRefresh: The refresh command of the pack sections, or nil
    ///     for no button.
    ///   - query: The starting search text. Snapshot tests set it.
    ///   - layout: `.fixed` for the Mac popover, `.fill` for the iOS sheet.
    ///   - onClose: Closes the picker, after a pick and on Esc. Nil uses
    ///     the environment's `dismiss`, which ends a SwiftUI presentation.
    ///   - onPick: Called with the picked emoji, before the picker closes.
    public init(
        catalog: EmojiCatalog,
        recents: [String],
        packs: [ImagePack] = [],
        imageLoader: ImageLoader? = nil,
        packRefresh: ImagePackRefreshControl? = nil,
        query: String = "",
        layout: Layout = .fixed,
        onClose: (@MainActor () -> Void)? = nil,
        onPick: @escaping @MainActor (String) -> Void
    ) {
        self.init(
            catalog: catalog,
            recents: recents,
            packs: packs,
            imageLoader: imageLoader,
            packRefresh: packRefresh,
            query: query,
            layout: layout,
            onClose: onClose,
            onPickEntry: { onPick($0.value) }
        )
    }

    /// The picker of the composer's emoji button (MATRIX-234): the same view
    /// and keys as the reaction picker. A pick gives the composer the emoji
    /// as a `ComposerEmojiPick`, so a custom emoji keeps its shortcode for
    /// the `:name:` token. The parameters are the ones of the reaction init.
    public static func composer(
        catalog: EmojiCatalog,
        recents: [String],
        packs: [ImagePack] = [],
        imageLoader: ImageLoader? = nil,
        packRefresh: ImagePackRefreshControl? = nil,
        layout: Layout = .fixed,
        onClose: (@MainActor () -> Void)? = nil,
        onPick: @escaping @MainActor (ComposerEmojiPick) -> Void
    ) -> ReactionPickerView {
        ReactionPickerView(
            catalog: catalog,
            recents: recents,
            packs: packs,
            imageLoader: imageLoader,
            packRefresh: packRefresh,
            query: "",
            layout: layout,
            onClose: onClose,
            onPickEntry: { onPick(ComposerEmojiPick(entry: $0)) }
        )
    }

    /// No default values, so a call with a trailing closure always finds
    /// the public init.
    private init(
        catalog: EmojiCatalog,
        recents: [String],
        packs: [ImagePack],
        imageLoader: ImageLoader?,
        packRefresh: ImagePackRefreshControl?,
        query: String,
        layout: Layout,
        onClose: (@MainActor () -> Void)?,
        onPickEntry: @escaping @MainActor (EmojiCatalog.Entry) -> Void
    ) {
        self.catalog = catalog
        self.recents = recents
        self.packs = packs.map(ImagePackSection.init)
        self.imageLoader = imageLoader
        self.packRefresh = packRefresh
        self.layout = layout
        self.onClose = onClose
        self.onPick = onPickEntry
        self._query = State(initialValue: query)
    }

    // MARK: - Derived state

    var gridContent: EmojiPickerContent {
        EmojiPickerContent(catalog: catalog, packs: packs, query: query)
    }

    /// The recent emoji the top row shows: distinct, at most one row of
    /// `columns`. An image key that another client put in the shared list is
    /// left out: it works only in the chats of its workspace.
    func recentRow(columns: Int) -> [EmojiCatalog.Entry] {
        var row: [EmojiCatalog.Entry] = []
        for emoji in recents where !emoji.isEmpty && !ImagePack.isImageKey(emoji) && !row.contains(where: { $0.value == emoji }) {
            row.append(catalog.entry(for: emoji) ?? EmojiCatalog.Entry(value: emoji, name: "", group: "", subgroup: ""))
            if row.count == columns { break }
        }
        return row
    }

    // MARK: - Body

    public var body: some View {
        sizedContent
            .onAppear { isSearchFocused = Self.focusesSearchAtOpen }
            .onChange(of: query) { _, _ in selection = nil }
        #if os(macOS)
            .onExitCommand(perform: close)
        #endif
    }

    func recentsSection(_ emoji: [EmojiCatalog.Entry], metrics: ReactionPickerMetrics) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            sectionTitle(Text("Recent"))
            HStack(spacing: 0) {
                ForEach(emoji) { entry in
                    cell(entry, isSelected: false, metrics: metrics)
                }
            }
        }
    }

    /// The search field. The arrow keys move in a grid of `columns`.
    func searchField(columns: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search emoji", text: $query)
                .textFieldStyle(.plain)
                .focused($isSearchFocused)
                .onSubmit(pickSelection)
                .onKeyPress(.upArrow) { move(.up, columns: columns) }
                .onKeyPress(.downArrow) { move(.down, columns: columns) }
                .onKeyPress(.leftArrow) { move(.left, columns: columns) }
                .onKeyPress(.rightArrow) { move(.right, columns: columns) }
                .onKeyPress(.escape) {
                    close()
                    return .handled
                }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: Self.cornerRadius)
                .fill(Color.primary.opacity(0.06))
        )
    }

    func grid(_ content: EmojiPickerContent, selected: Int?, metrics: ReactionPickerMetrics) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                if content.entries.isEmpty {
                    Text("No emoji found")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
                }
                LazyVGrid(
                    columns: Array(repeating: GridItem(.fixed(metrics.cellSize), spacing: 0), count: metrics.columns),
                    alignment: .leading,
                    spacing: 0
                ) {
                    let refreshSection: Int? = content.sections.first(where: \.isImagePack)?.id
                    ForEach(content.sections) { section in
                        Section {
                            ForEach(Array(section.entries.enumerated()), id: \.element.id) { offset, entry in
                                cell(entry, isSelected: section.startIndex + offset == selected, metrics: metrics)
                            }
                        } header: {
                            if let title = section.title {
                                HStack(spacing: 6) {
                                    sectionTitle(Text(verbatim: title))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    if let packRefresh, section.id == refreshSection {
                                        ImagePackRefreshButton(control: packRefresh)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 6)
                            }
                        }
                    }
                }
            }
            .frame(height: layout == .fixed ? Self.gridHeight : nil)
            .frame(maxHeight: layout == .fill ? .infinity : nil)
            .onChange(of: selection) { _, newSelection in
                guard let newSelection, content.entries.indices.contains(newSelection) else { return }
                proxy.scrollTo(content.entries[newSelection].id)
            }
            .onChange(of: query) { _, _ in
                guard let first = content.entries.first else { return }
                proxy.scrollTo(first.id, anchor: .top)
            }
        }
    }

    /// The selected or pointed-at emoji and its name: the CLDR name, or the
    /// shortcode of a custom emoji.
    func nameLine(_ content: EmojiPickerContent, selected: Int?) -> some View {
        let entry: EmojiCatalog.Entry? = hovered ?? selected.map { content.entries[$0] }
        return HStack(spacing: 6) {
            if let entry {
                ReactionPickerGlyph(entry: entry, fontSize: Self.footerEmojiFontSize, imageLoader: imageLoader)
            }
            if let name = entry?.name, !name.isEmpty {
                Text(verbatim: name)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22, alignment: .leading)
    }

    func sectionTitle(_ title: Text) -> some View {
        title
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    /// One emoji button. A custom emoji draws its image in the same cell as a
    /// Unicode emoji, with the shortcode as tooltip and accessibility label.
    func cell(_ entry: EmojiCatalog.Entry, isSelected: Bool, metrics: ReactionPickerMetrics) -> some View {
        let label: String = entry.name.isEmpty ? entry.value : entry.name
        return Button {
            pick(entry)
        } label: {
            cellGlyph(entry, metrics: metrics)
                .frame(width: metrics.cellSize, height: metrics.cellSize)
                .background(
                    RoundedRectangle(cornerRadius: Self.cornerRadius)
                        .fill(highlight(isSelected: isSelected, isHovered: hovered?.id == entry.id))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(Text(verbatim: label))
        .onHover { hovering in
            if hovering {
                hovered = entry
            } else if hovered?.id == entry.id {
                hovered = nil
            }
        }
    }

    func highlight(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected { return Color.accentColor.opacity(0.25) }
        if isHovered { return Color.primary.opacity(0.08) }
        return Color.clear
    }
}

// MARK: - Layout

extension ReactionPickerView {
    /// The content at the size of the layout. `.fixed` has no geometry
    /// reader, so the Mac popover keeps its size. `.fill` reads its width
    /// for the column count and fills the space it gets.
    @ViewBuilder var sizedContent: some View {
        switch layout {
        case .fixed:
            content(.fixed)
                .frame(width: Self.width)
        case .fill:
            GeometryReader { proxy in
                content(.fill(width: proxy.size.width, padding: Self.padding))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
    }

    /// From the top: the recents row, the search field, the grid, and in
    /// the fixed layout the name line. The fill layout gives that space to
    /// the grid: on touch the name line showed only the first or the
    /// selected entry.
    func content(_ metrics: ReactionPickerMetrics) -> some View {
        let visible: EmojiPickerContent = gridContent
        let selected: Int? = visible.effectiveSelection(selection)
        let recentEmoji: [EmojiCatalog.Entry] = recentRow(columns: metrics.columns)

        return VStack(alignment: .leading, spacing: 8) {
            if !recentEmoji.isEmpty {
                recentsSection(recentEmoji, metrics: metrics)
            }
            searchField(columns: metrics.columns)
            grid(visible, selected: selected, metrics: metrics)
            if layout == .fixed {
                nameLine(visible, selected: selected)
            }
        }
        .padding(Self.padding)
    }

    /// The glyph of a cell at the glyph size of the layout: a Unicode emoji
    /// at that font size, or a custom emoji image with that side.
    func cellGlyph(_ entry: EmojiCatalog.Entry, metrics: ReactionPickerMetrics) -> ReactionPickerGlyph {
        ReactionPickerGlyph(entry: entry, fontSize: metrics.emojiFontSize, imageLoader: imageLoader)
    }
}

// MARK: - Behavior

extension ReactionPickerView {
    func close() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    func pick(_ entry: EmojiCatalog.Entry) {
        onPick(entry)
        close()
    }

    /// Return: picks the selection, which is the first match until an arrow
    /// key moves it.
    func pickSelection() {
        let visible: EmojiPickerContent = gridContent
        guard let index = visible.effectiveSelection(selection) else { return }
        pick(visible.entries[index])
    }

    /// An arrow key: moves the selection in a grid of `columns`, the column
    /// count of the layout.
    func move(_ move: EmojiPickerContent.Move, columns: Int) -> KeyPress.Result {
        let visible: EmojiPickerContent = gridContent
        guard let current = visible.effectiveSelection(selection),
              let next = visible.index(after: move, from: current, columns: columns)
        else { return .ignored }
        hovered = nil
        selection = next
        return .handled
    }
}

#Preview {
    ReactionPickerView(catalog: .bundled, recents: ["😂", "🔥", "👀", "🙏"]) { _ in }
}
