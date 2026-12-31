import AppKit
import Models
import OSLog
import UI

/// A link preview card reserves its image box from the event, so an image
/// that arrives changes no row height (MATRIX-339). An image that fails for
/// good takes its box away, and the row is measured again, as for a music
/// link title (MATRIX-191) and with the scroll anchor of a loaded reply
/// quote (`TimelineReplyQuoteHeights.swift`).
extension TimelineViewController {
    func listenForLinkPreviewImageFailures() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLinkPreviewImageFailure(_:)),
            name: LinkPreviewFailedImages.didFail,
            object: nil
        )
    }

    /// An image failed. The view of a visible row draws no box by itself (it
    /// reads `LinkPreviewFailedImages`), but the row keeps its old height
    /// until it is measured again. The re-measure runs after the current
    /// pass, once for the failures that come together.
    @objc func handleLinkPreviewImageFailure(_ notification: Notification) {
        guard let key = notification.userInfo?[LinkPreviewFailedImages.keyKey] as? String else { return }
        let isFirst = pendingLinkPreviewImageKeys.isEmpty
        pendingLinkPreviewImageKeys.insert(key)
        guard isFirst else { return }
        DispatchQueue.main.async { [weak self] in
            self?.remeasureRowsForLinkPreviewImages()
        }
    }

    /// Measures again the rows whose cards show one of the failed images: a
    /// new revision drops each cached height (S-32). The S-33 anchor holds
    /// the visible content still.
    func remeasureRowsForLinkPreviewImages() {
        let keys = pendingLinkPreviewImageKeys
        pendingLinkPreviewImageKeys = []
        var changed = IndexSet()
        for (index, row) in timelineRows.enumerated() {
            guard let cards = row.heightFingerprint?.linkPreviews,
                  LinkPreviewFailedImages.cards(cards, showAnImageOf: keys)
            else { continue }
            rowRevisions[row.uniqueId, default: 0] += 1
            changed.insert(index)
        }
        guard !changed.isEmpty else { return }
        Logger.timelineTableView.debug("link preview images: re-measuring \(changed.count) rows")

        let anchor = currentScrollAnchor()
        // Zero duration for the MATRIX-49 reason: a re-noted row must not be
        // clipped to its old frame while an implicit animation runs.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false

            tableView.noteHeightOfRows(withIndexesChanged: changed)
            if let anchor {
                tableView.tile()
                restoreScrollAnchor(anchor)
            } else if case .row = liveResizeHold {
                tableView.tile()
                holdLiveResizeAnchor()
            }
        }
    }
}
