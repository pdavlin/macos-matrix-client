import Models
import OSLog
import UIKit

/// A link preview card reserves its image box from the event, so an image
/// that arrives changes no row height (MATRIX-338). An image that fails to
/// load takes its box away, and the row is measured again, as for a music
/// link title (MATRIX-191, `TimelineCollectionMusicLinkTitles.swift`).
extension TimelineCollectionController {
    func listenForLinkPreviewImageFailures() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLinkPreviewImageFailure(_:)),
            name: LinkPreviewImageFailures.didFail,
            object: nil
        )
    }

    /// An image failed. The re-measure runs after the current pass, once for
    /// the failures that come together.
    @objc func handleLinkPreviewImageFailure(_ notification: Notification) {
        guard let key = notification.userInfo?[LinkPreviewImageFailures.keyKey] as? String else { return }
        let isFirst = pendingLinkPreviewImageKeys.isEmpty
        pendingLinkPreviewImageKeys.insert(key)
        guard isFirst else { return }
        DispatchQueue.main.async { [weak self] in
            self?.remeasureRowsForLinkPreviewImages()
        }
    }

    /// Measures again the rows whose cards show one of the failed images: a
    /// new revision drops each cached height. The scroll anchor holds, so a
    /// row above the visible rows does not move them.
    func remeasureRowsForLinkPreviewImages() {
        let keys = pendingLinkPreviewImageKeys
        pendingLinkPreviewImageKeys = []
        var changedRows = IndexSet()
        for (index, row) in rows.enumerated() where row.showsLinkPreviewImage(ofAnyOf: keys) {
            rowRevisions[row.uniqueId, default: 0] += 1
            changedRows.insert(index)
        }
        guard !changedRows.isEmpty else { return }
        Logger.timelineIOS.debug("link preview images: re-measuring \(changedRows.count) rows")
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

extension TimelineRow {
    /// True when one of the row's link preview cards has an image of `keys`.
    func showsLinkPreviewImage(ofAnyOf keys: Set<String>) -> Bool {
        guard let cards = heightFingerprint?.linkPreviews, !cards.isEmpty else { return false }
        return cards.contains { card in
            card.image.map { keys.contains($0.key) } ?? false
        }
    }
}
