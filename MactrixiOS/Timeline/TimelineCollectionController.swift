import Models
import OSLog
import SwiftUI
import Tokens
import UI
import UIKit
import Utils

/// The iOS timeline container (MATRIX-85): a flipped `UICollectionView` on a
/// stack layout fed by pre-measured heights, with `UIHostingConfiguration`
/// cells that render the shared row views.
///
/// The update model mirrors the Mac `TimelineViewController`:
/// - One `rows` array, newest first, holding the typing row (newest end), the
///   item rows, and the pagination row (oldest end). Heights, the cache, the
///   sender grouping, and the scroll anchor all address rows through it.
/// - Structural changes apply at once, as one non-animated step with the
///   measured-delta anchor compensation (S-33).
/// - Content-only changes queue for a display-link drain (MATRIX-57), and only
///   a height-relevant change re-measures (MATRIX-63 fingerprints).
@MainActor
final class TimelineCollectionController: NSObject {
    let feed: TimelineFeed
    var rowContext: TimelineRowContext

    let layout = TimelineStackLayout()
    let collectionView: TimelineCollectionView

    var dataSource: UICollectionViewDiffableDataSource<Int, String>?
    /// The snapshot the collection view shows, mutated in place per change
    /// (S-34): one section, items in `rows` order.
    var snapshot = NSDiffableDataSourceSnapshot<Int, String>()

    var rows: [TimelineRow] = []
    /// Decoration rows at the newest end (the typing row). Item index `i`
    /// lives at row index `i + leadingDecorationCount`.
    var leadingDecorationCount = 0
    /// Decoration rows at the oldest end (pagination activity or failure).
    var trailingDecorationCount = 0

    var itemRowCount: Int {
        rows.count - leadingDecorationCount - trailingDecorationCount
    }

    /// Row heights keyed by (row id, width, cell tokens), invalidated by
    /// content revision (S-32). Two widths are kept, so rotating back costs
    /// no measures (MATRIX-98).
    var heightCache = TimelineWidthHeightCache<TimelineCellTokens>()
    /// Per-row content revision, bumped by a height-relevant content change.
    var rowRevisions: [String: Int] = [:]
    /// Per-row sender-header answer, keyed by identity so a renumbering
    /// structural change cannot misapply it. Absent means no header.
    var senderHeaders: Set<String> = []

    /// Content-only updates owed to the collection view (MATRIX-57).
    var pendingRowUpdates = TimelineRowUpdateQueue<TimelineRow>()
    /// MATRIX-285: drops upload progress ticks that would not change what a
    /// row draws, as the Mac table does (MATRIX-107).
    var uploadProgressThrottle = MediaUploadThrottle()
    /// True once a reset, or a fallback resync, ran in the current batch.
    /// The batch loop stops there: the rebuild already holds every later
    /// change (MATRIX-130, MATRIX-132).
    var batchDidResync = false
    var rowUpdateDisplayLink: CADisplayLink?
    var unpacedRowUpdateDrainScheduled = false

    /// True while a compensation writes the content offset.
    var isAdjustingScrollAnchor = false
    var scrollReportScheduled = false
    /// True while an animation scrolls to the newest end (MATRIX-301).
    var isScrollingToNewestEnd = false
    /// The newest end before the composer grew under a finger that drags, or
    /// nil (MATRIX-301): `setBottomInset(_:)`.
    var newestEndUnderDrag: CGFloat?
    var timelineFetchTask: Task<Void, Never>?
    var handledScrollToBottomRequests: Int
    var handledFocusRequestId: String?
    var pendingFocus = false
    var focusScrollScheduled = false

    /// The width of the last pass that read every row (MATRIX-98).
    var laidOutWidth: CGFloat = 0
    /// Rows a width change left unmeasured at `laidOutWidth`, with the height
    /// each holds until the drain measures it: its height at the old width.
    var widthPlaceholders: [String: CGFloat] = [:]
    /// The same rows in drain order, the row nearest the viewport last.
    var widthRemeasureQueue: [String] = []
    /// The anchor a width change holds, restored after the pass.
    var widthChangeAnchor: WidthChangeAnchor?
    /// The keys of the music link titles that arrived since the last
    /// re-measure (MATRIX-254, `TimelineCollectionMusicLinkTitles.swift`).
    var pendingMusicLinkTitleKeys: [String] = []
    /// The link preview images that failed since the last re-measure
    /// (MATRIX-338, `TimelineCollectionLinkPreviews.swift`).
    var pendingLinkPreviewImageKeys: Set<String> = []

    /// Offscreen measurement. One view type for cells and measurement, so a
    /// measured height is the drawn height. A measured row runs none of its
    /// actions (MATRIX-220).
    private let rowMeasurer = OffscreenRowMeasurer()

    init(feed: TimelineFeed, rowContext: TimelineRowContext) {
        self.feed = feed
        self.rowContext = rowContext
        collectionView = TimelineCollectionView(frame: .zero, collectionViewLayout: layout)
        // A request made before this container existed is not a request to
        // this container.
        handledScrollToBottomRequests = feed.scrollToBottomRequests
        super.init()

        // Start from the current display order and take ownership of the
        // change queue, so the first update applies only what happens next.
        rows = uniqueDisplayRows()
        _ = feed.drainRowChanges()
        refreshDecorationRows(applying: false)
        regroup(0 ..< rows.count)

        configureCollectionView()
        rebuildSnapshot()
        observeFeed()
        listenForMusicLinkTitles()
        listenForLinkPreviewImageFailures()
        scheduleScrollReport()
    }

    private func configureCollectionView() {
        layout.heightSource = self

        // The flip puts the document origin, row 0, the newest message, at
        // the bottom of the screen. See `TimelineStackLayout`.
        collectionView.transform = TimelineStackLayout.cellTransform
        collectionView.backgroundColor = .systemBackground
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .interactive
        // The status-bar tap scrolls to the document origin, which the flip
        // makes the newest end. The scroll-to-bottom chip owns that move.
        collectionView.scrollsToTop = false
        collectionView.delegate = self
        // Heights come from the layout, never from a cell (MATRIX-98): a
        // hosted cell's size invalidation would only re-run the layout.
        collectionView.selfSizingInvalidation = .disabled
        collectionView.didLayoutSubviews = { [weak self] in
            self?.collectionViewDidLayout()
        }

        let provider: UICollectionViewDiffableDataSource<Int, String>.CellProvider = { [weak self] collectionView, indexPath, _ in
            self?.cell(in: collectionView, at: indexPath) ?? UICollectionViewCell()
        }
        dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView, cellProvider: provider)
    }

    // MARK: - Cells

    /// Reuse identifiers registered so far. `TimelineRow.reuseId` keeps a
    /// recycled cell's SwiftUI tree structurally close to the row it gets.
    private var registeredReuseIds: Set<String> = []

    private func cell(in collectionView: UICollectionView, at indexPath: IndexPath) -> UICollectionViewCell {
        guard rows.indices.contains(indexPath.item) else { return UICollectionViewCell() }
        let row = rows[indexPath.item]
        if !registeredReuseIds.contains(row.reuseId) {
            collectionView.register(TimelineCell.self, forCellWithReuseIdentifier: row.reuseId)
            registeredReuseIds.insert(row.reuseId)
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: row.reuseId, for: indexPath)
        cell.contentConfiguration = contentConfiguration(for: row)
        return cell
    }

    func contentConfiguration(for row: TimelineRow) -> UIContentConfiguration {
        UIHostingConfiguration { rowView(for: row) }
            .margins(.all, 0)
            .minSize(width: nil, height: 0)
    }

    private func rowView(for row: TimelineRow) -> TimelineRowContent {
        TimelineRowContent(
            row: row,
            showsSenderHeader: senderHeaders.contains(row.uniqueId),
            // MATRIX-280: a merged chat's row acts on its own member room.
            context: rowContext.forRow(row.uniqueId)
        )
    }

    /// Redraws a visible row in place. An offscreen row needs nothing: its
    /// cell is configured from `rows` when it appears.
    func reconfigureVisibleCell(atRow row: Int) {
        guard let cell = collectionView.cellForItem(at: IndexPath(item: row, section: 0)) else { return }
        cell.contentConfiguration = contentConfiguration(for: rows[row])
    }

    // MARK: - Sender grouping

    /// Re-answers the sender-header question for `range`, and returns the row
    /// indices whose answer changed. A changed answer is a height change: the
    /// cache keys on it through `TimelineCellTokens`.
    @discardableResult
    func regroup(_ range: Range<Int>) -> [Int] {
        var changed: [Int] = []
        for index in range where rows.indices.contains(index) {
            let row = rows[index]
            let older = index + 1 < rows.count ? rows[index + 1] : nil
            let shows = TimelineSenderGrouping.showsSenderHeader(row, olderNeighbor: older)
            if shows != senderHeaders.contains(row.uniqueId) {
                if shows {
                    senderHeaders.insert(row.uniqueId)
                } else {
                    senderHeaders.remove(row.uniqueId)
                }
                changed.append(index)
            }
        }
        return changed
    }

    // MARK: - Feed observation

    /// Watches the feed and applies its changes after the write that caused
    /// them, outside any SwiftUI update pass (the S-54 re-entrancy).
    ///
    /// Tracking is one-shot and re-armed from the hop, so a burst of writes in
    /// one runloop turn costs one update.
    private func observeFeed() {
        withObservationTracking {
            feed.touchObservedState()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeFeed()
                self.update()
            }
        }
    }

    /// Applies everything the feed changed since the last update.
    func update() {
        applyPendingTimelineChanges()
        refreshDecorationRows(applying: true)
        handleScrollToBottomRequests()
        handleFocusRequest()
    }

    /// The row context changed (typography, own user, receipts flag): every
    /// height is suspect and every visible cell redraws. A change of the
    /// thread reply rule (MATRIX-246) changes only the long-press menu: the
    /// visible cells redraw, and the heights stay.
    func rowContextDidChange(from old: TimelineRowContext) {
        let changesHeights = old.typography != rowContext.typography
            || old.showsReadReceipts != rowContext.showsReadReceipts
            || old.ownUserId != rowContext.ownUserId
        guard changesHeights || old.repliesInThreads != rowContext.repliesInThreads else { return }
        if changesHeights {
            heightCache.invalidateAll()
            clearWidthPlaceholders()
        }
        for indexPath in collectionView.indexPathsForVisibleItems {
            reconfigureVisibleCell(atRow: indexPath.item)
        }
        if changesHeights {
            layout.invalidateLayout()
        }
    }

    // MARK: - Measurement

    /// Measures one row offscreen at `width`: the source behind the cache,
    /// called only on a miss.
    func measureRowHeight(_ row: TimelineRow, width: CGFloat) -> CGFloat {
        rowMeasurer.size(of: rowView(for: row), in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    func cellTokens(for row: TimelineRow) -> TimelineCellTokens {
        TimelineCellTokens(typography: rowContext.typography, showsSenderHeader: senderHeaders.contains(row.uniqueId))
    }
}

/// The per-row half of a height cache key: the active typography, and whether
/// the row draws the sender header. Either changing re-measures the row.
struct TimelineCellTokens: Hashable {
    let typography: TimelineTypography
    let showsSenderHeader: Bool
}

extension TimelineCollectionController: TimelineStackLayoutHeightSource {
    func rowHeights(forWidth width: CGFloat) -> [CGFloat] {
        guard width > 0 else { return Array(repeating: 1, count: rows.count) }
        let previousWidth = laidOutWidth
        laidOutWidth = width
        if previousWidth > 0, previousWidth != width, !rows.isEmpty {
            return heightsAcrossWidthChange(from: previousWidth, to: width)
        }
        var heights: [CGFloat] = []
        heights.reserveCapacity(rows.count)
        for row in rows {
            heights.append(height(of: row, width: width))
        }
        return heights
    }

    func rowHeight(atRow row: Int, forWidth width: CGFloat) -> CGFloat {
        guard width > 0, rows.indices.contains(row) else { return 1 }
        return height(of: rows[row], width: width)
    }

    /// One row's height at `width`: the cached height, the placeholder a
    /// width change left (MATRIX-98), or a measure.
    func height(of row: TimelineRow, width: CGFloat) -> CGFloat {
        let tokens = cellTokens(for: row)
        let revision = rowRevisions[row.uniqueId] ?? 0
        if !widthPlaceholders.isEmpty, let placeholder = widthPlaceholders[row.uniqueId] {
            if let height = heightCache.validHeight(for: row, width: width, tokens: tokens, revision: revision) {
                widthPlaceholders[row.uniqueId] = nil
                return height
            }
            return placeholder
        }
        return heightCache.height(for: row, width: width, tokens: tokens, revision: revision) { row, width in
            self.measureRowHeight(row, width: width)
        }
    }
}
