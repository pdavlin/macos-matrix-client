import CoreGraphics

public extension ReactionPickerView {
    /// How the picker takes its space (MATRIX-327).
    enum Layout: Sendable {
        /// The Mac popover: a box of a fixed size, 9 columns of 32 pt cells
        /// and a grid 256 pt high.
        case fixed
        /// The iOS sheet: the picker fills the space that it gets. The
        /// column count comes from the width, each cell is at least 44 pt,
        /// and the grid takes all the height under the search field.
        case fill
    }
}

/// The grid size of one picker layout: the column count, the cell size, and
/// the size of the emoji glyph in a cell. A custom emoji image gets the
/// glyph size as its side.
struct ReactionPickerMetrics: Equatable {
    let columns: Int
    let cellSize: CGFloat
    let emojiFontSize: CGFloat

    /// The Mac popover. These values must not change: the Mac snapshots
    /// and the popover size use them.
    static let fixed = ReactionPickerMetrics(columns: 9, cellSize: 32, emojiFontSize: 22)

    /// The smallest cell of the fill layout: the iOS minimum tap size.
    static let minimumFillCellSize: CGFloat = 44
    /// The emoji glyph of the fill layout.
    static let fillEmojiFontSize: CGFloat = 32

    /// The metrics of the fill layout for a picker of a width.
    ///
    /// The grid is the width less the picker's padding on the two sides. It
    /// has as many columns of at least `minimumFillCellSize` as fit, at least
    /// one, and the cells share the grid width.
    ///
    /// Example: a 393 pt wide iPhone gives a 373 pt grid, so 8 columns of
    /// about 46.6 pt.
    ///
    /// - Parameters:
    ///   - width: The width of the whole picker, with its padding.
    ///   - padding: The picker's padding on each side.
    static func fill(width: CGFloat, padding: CGFloat) -> ReactionPickerMetrics {
        let gridWidth: CGFloat = max(width - 2 * padding, 0)
        let columns = max(Int((gridWidth / minimumFillCellSize).rounded(.down)), 1)
        let cellSize: CGFloat = max(gridWidth / CGFloat(columns), minimumFillCellSize)
        return ReactionPickerMetrics(columns: columns, cellSize: cellSize, emojiFontSize: fillEmojiFontSize)
    }
}
