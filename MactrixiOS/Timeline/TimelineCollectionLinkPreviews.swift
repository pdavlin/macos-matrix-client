import Models
import OSLog
import UIKit

/// A link preview card reserves its image box from the event, so an image
/// that arrives changes no row height (MATRIX-338). An image that fails to
/// load takes its box away, and the row is measured again, as for a music
/// link title (MATRIX-191, `TimelineCollectionMusicLinkTitles.swift`).
///
/// A fetched card (MATRIX-341) arrives after the row's first layout, unless
/// the store had it then. When the cards of a link change, the rows that
/// hold the link are measured again with the same anchor.
extension TimelineCollectionController {
    func listenForLinkPreviewChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleLinkPreviewImageFailure(_:)),
            name: LinkPreviewImageFailures.didFail,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleFetchedLinkPreviews(_:)),
            name: FetchedLinkPreviewStore.didChange,
            object: nil
        )
    }

    /// The cards of links changed. The cell draws them by itself (it reads
    /// the store), but the row keeps its old height until it is measured
    /// again, after the current pass.
    @objc func handleFetchedLinkPreviews(_ notification: Notification) {
        guard let keys = notification.userInfo?[FetchedLinkPreviewStore.changedKeysKey] as? [String], !keys.isEmpty else { return }
        let changed = Set(keys)
        DispatchQueue.main.async { [weak self] in
            self?.remeasureRowsForFetchedLinkPreviews(changed)
        }
    }

    /// Measures again the rows that hold a link of `keys`.
    func remeasureRowsForFetchedLinkPreviews(_ keys: Set<String>) {
        remeasureRows(where: { $0.mayShowFetchedLinkPreview(ofAnyOf: keys) }, reason: "fetched link previews")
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
        remeasureRows(where: { $0.showsLinkPreviewImage(ofAnyOf: keys) }, reason: "link preview images")
    }

    /// Measures again the rows that `test` picks: a new revision drops each
    /// cached height. The scroll anchor holds, so a row above the visible
    /// rows does not move them.
    private func remeasureRows(where test: (TimelineRow) -> Bool, reason: String) {
        var changedRows = IndexSet()
        for (index, row) in rows.enumerated() where test(row) {
            rowRevisions[row.uniqueId, default: 0] += 1
            changedRows.insert(index)
        }
        guard !changedRows.isEmpty else { return }
        Logger.timelineIOS.debug("\(reason, privacy: .public): re-measuring \(changedRows.count) rows")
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

@MainActor
extension TimelineRow {
    /// True when one of the row's link preview cards, bundled or fetched
    /// (MATRIX-341), has an image of `keys`.
    func showsLinkPreviewImage(ofAnyOf keys: Set<String>) -> Bool {
        guard let fingerprint = heightFingerprint else { return false }
        let cards = FetchedLinkPreviewStore.shared.cards(adding: fingerprint.fetchableLinks, to: fingerprint.linkPreviews)
        return cards.contains { card in
            card.image.map { keys.contains($0.key) } ?? false
        }
    }
}
