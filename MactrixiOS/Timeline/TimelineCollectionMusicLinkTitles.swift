import Models
import OSLog
import UIKit

/// A Spotify title replaces a URL and can change a row's height (MATRIX-191,
/// MATRIX-254). The body that shows the link draws the title by itself (it
/// reads the store), but the row keeps the height of the URL until it is
/// measured again. The Mac `TimelineViewController` does the same with the
/// same row rule (`TimelineRow.mayShowMusicLinkTitle(ofAnyOf:)`).
extension TimelineCollectionController {
    func listenForMusicLinkTitles() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMusicLinkTitles(_:)),
            name: MusicLinkTitleStore.titlesDidChange,
            object: nil
        )
    }

    /// Titles arrived. The re-measure runs after the current pass, once for
    /// the titles that arrive together.
    @objc func handleMusicLinkTitles(_ notification: Notification) {
        guard let keys = notification.userInfo?[MusicLinkTitleStore.changedKeysKey] as? [String], !keys.isEmpty else { return }
        let isFirst = pendingMusicLinkTitleKeys.isEmpty
        pendingMusicLinkTitleKeys += keys
        guard isFirst else { return }
        DispatchQueue.main.async { [weak self] in
            self?.remeasureRowsForMusicLinkTitles()
        }
    }

    /// Measures again the rows whose HTML body can hold a link of the new
    /// titles: a new revision drops each cached height. The scroll anchor
    /// holds, as for any other height change.
    private func remeasureRowsForMusicLinkTitles() {
        let keys = pendingMusicLinkTitleKeys
        pendingMusicLinkTitleKeys = []
        var changedRows = IndexSet()
        for (index, row) in rows.enumerated() where row.mayShowMusicLinkTitle(ofAnyOf: keys) {
            rowRevisions[row.uniqueId, default: 0] += 1
            changedRows.insert(index)
        }
        guard !changedRows.isEmpty else { return }
        Logger.timelineIOS.debug("music link titles: re-measuring \(changedRows.count) rows")
        let anchor = currentScrollAnchor()
        UIView.performWithoutAnimation {
            layout.invalidateHeights(ofRows: changedRows)
            collectionView.layoutIfNeeded()
            if let anchor {
                restoreScrollAnchor(anchor)
            }
        }
        scheduleScrollReport()
    }
}
