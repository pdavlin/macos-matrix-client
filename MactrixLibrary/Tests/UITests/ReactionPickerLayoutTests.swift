import CoreGraphics
import Models
import Testing
@testable import UI

/// MATRIX-327: the grid sizes of the two picker layouts. The fill layout is
/// the iOS sheet: its column count comes from the width of the picker.
@MainActor
struct ReactionPickerLayoutTests {
    private let padding = ReactionPickerView.padding

    /// The Mac popover keeps its size: 9 columns of 32 pt, a 22 pt glyph.
    @Test func theFixedLayoutKeepsTheMacSize() {
        #expect(ReactionPickerMetrics.fixed == ReactionPickerMetrics(columns: 9, cellSize: 32, emojiFontSize: 22))
        #expect(ReactionPickerView.width == 308)
    }

    /// The column count of some iPhone and iPad widths.
    @Test(arguments: [
        (CGFloat(320), 6), // iPhone SE (1st generation)
        (CGFloat(375), 8), // iPhone SE (3rd generation)
        (CGFloat(393), 8), // iPhone 16 Pro
        (CGFloat(402), 8), // iPhone 17
        (CGFloat(440), 9), // iPhone 16 Pro Max
        (CGFloat(874), 19), // iPhone 17 in landscape
        (CGFloat(1024), 22), // iPad
    ])
    func theFillColumnsComeFromTheWidth(width: CGFloat, columns: Int) {
        #expect(ReactionPickerMetrics.fill(width: width, padding: padding).columns == columns)
    }

    /// The cells share the grid width, at least 44 pt each, with a 32 pt
    /// glyph.
    @Test(arguments: [CGFloat(320), 375, 393, 402, 440, 874, 1024])
    func theFillCellsShareTheGridWidth(width: CGFloat) {
        let metrics = ReactionPickerMetrics.fill(width: width, padding: padding)
        #expect(metrics.cellSize >= ReactionPickerMetrics.minimumFillCellSize)
        #expect(abs(CGFloat(metrics.columns) * metrics.cellSize - (width - 2 * padding)) < 0.001)
        #expect(metrics.emojiFontSize == 32)
    }

    /// A custom emoji of an image pack gets the glyph size of the fill
    /// layout, as a Unicode emoji does: its image is 32 pt on each side.
    @Test func aPackEmojiInTheFillLayoutGetsTheFillGlyphSize() throws {
        let pack = ImagePack(
            key: "acme",
            displayName: "Acme emojis",
            emoji: [ImagePackEmoji(shortcode: "party_parrot", url: "mxc://example.org/1")]
        )
        let picker = ReactionPickerView(catalog: .bundled, recents: [], packs: [pack], layout: .fill) { _ in }
        let packEntry = try #require(picker.gridContent.sections.first(where: \.isImagePack)?.entries.first)
        let unicodeEntry = try #require(picker.gridContent.sections.first(where: { !$0.isImagePack })?.entries.first)
        let metrics = ReactionPickerMetrics.fill(width: 402, padding: padding)

        #expect(packEntry.isImage)
        #expect(picker.cellGlyph(packEntry, metrics: metrics).fontSize == ReactionPickerMetrics.fillEmojiFontSize)
        #expect(picker.cellGlyph(unicodeEntry, metrics: metrics).fontSize == 32)
        #expect(picker.cellGlyph(packEntry, metrics: .fixed).fontSize == 22)
    }

    /// A width too small for one cell, as in the first layout pass, still
    /// gives one column of the smallest cell.
    @Test(arguments: [CGFloat(0), 30, 50])
    func aNarrowWidthGivesOneColumn(width: CGFloat) {
        let metrics = ReactionPickerMetrics.fill(width: width, padding: padding)
        #expect(metrics.columns == 1)
        #expect(metrics.cellSize == ReactionPickerMetrics.minimumFillCellSize)
    }
}
