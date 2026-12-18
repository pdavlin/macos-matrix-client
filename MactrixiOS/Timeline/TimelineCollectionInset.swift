import CoreGraphics
import Models
import UIKit
import Utils

/// The space that the composer takes from the timeline (MATRIX-301).
enum TimelineComposerInset {
    /// The space between the newest row and the top of the composer. The
    /// value of the Mac `UI.TimelineComposerLayout`.
    static let gap: CGFloat = 8

    /// The timeline's inset at its newest end. `coveredHeight` is the height
    /// of everything over the timeline's bottom edge: the composer, and under
    /// it the home indicator or the keyboard.
    static func bottomInset(coveredHeight: CGFloat) -> CGFloat {
        coveredHeight > 0 ? coveredHeight + gap : 0
    }

    /// How far up from the bottom edge the composer hides the messages, for
    /// the inset that `bottomInset(coveredHeight:)` gives: up to the place
    /// where the fade is half opaque.
    static func hiddenHeight(forInset inset: CGFloat) -> CGFloat {
        max(0, inset - gap - ComposerGlassMetrics.fadeVisibleLength)
    }
}

/// The composer floats over the timeline's newest end (MATRIX-301).
///
/// The collection view goes to the bottom edge of the screen, and its inset
/// keeps the newest row above the composer. The view is flipped, so the
/// screen's bottom is the document origin, and the inset is the **top**
/// content inset. At the newest end the content offset is `-inset`, not 0.
///
/// One rule holds the reading position: a change of the inset keeps the
/// viewport's distance from the newest end. The row above the composer stays
/// above it while the composer grows, the keyboard moves, or the screen
/// turns, and a timeline at the newest end stays there. The Mac has the same
/// rule (MATRIX-198).
extension TimelineCollectionController {
    /// The content offset that shows the newest row above the composer.
    var newestEndOriginY: CGFloat {
        -collectionView.contentInset.top
    }

    /// How far the viewport is from the newest end. 0 at the newest end.
    var distanceFromNewestEnd: CGFloat {
        originY - newestEndOriginY
    }

    /// The content offset that shows the oldest row at the top edge.
    var oldestEndOriginY: CGFloat {
        ScrollAnchorMath.maximumOriginY(
            documentHeight: layout.geometry.contentHeight,
            viewportHeight: collectionView.bounds.height,
            minimumOriginY: newestEndOriginY
        )
    }

    /// Applies the inset of the composer and what is under it, and keeps the
    /// distance from the newest end.
    ///
    /// A finger that drags the timeline owns the offset, so a drag that
    /// closes the keyboard changes only the inset: the content follows the
    /// finger, and the composer follows the keyboard. A composer that grows
    /// then covers the newest row, and the end of the drag brings the row back
    /// (`returnsToNewestEnd(afterDragTo:)`).
    func setBottomInset(_ inset: CGFloat) {
        // UIKit rounds an offset to whole pixels. An inset between two pixels
        // would move the rows a little at each step of an animation.
        let scale = max(1, collectionView.traitCollection.displayScale)
        let inset = (max(0, inset) * scale).rounded() / scale
        guard collectionView.contentInset.top != inset else { return }
        let distance = distanceFromNewestEnd
        let isDragged = collectionView.isTracking && collectionView.isDragging
        if isDragged, inset > collectionView.contentInset.top, TimelineScrollMetrics.isAtBottom(originY: distance) {
            newestEndUnderDrag = newestEndOriginY
        }

        isAdjustingScrollAnchor = true
        collectionView.contentInset.top = inset
        collectionView.verticalScrollIndicatorInsets.top = inset
        if !isDragged {
            let target = ScrollAnchorMath.clamped(
                newestEndOriginY + distance,
                minimumOriginY: newestEndOriginY,
                maximumOriginY: oldestEndOriginY
            )
            if target != originY {
                collectionView.contentOffset = CGPoint(x: collectionView.contentOffset.x, y: target)
            }
        }
        isAdjustingScrollAnchor = false

        // A running animation still goes to the old end. A send does this:
        // the field gets smaller while the timeline scrolls to the message.
        if isScrollingToNewestEnd {
            scrollToNewestEnd()
        }
        scheduleScrollReport()
    }

    /// True when a drag that comes to rest at `offset` must show the newest row
    /// again: the timeline was at the newest end when the composer grew, and
    /// the user did not scroll away from there.
    func returnsToNewestEnd(afterDragTo offset: CGFloat) -> Bool {
        guard let oldEnd = newestEndUnderDrag else { return false }
        return TimelineScrollMetrics.isAtBottom(originY: offset - oldEnd)
    }

    /// Scrolls to the newest row, with an animation.
    func scrollToNewestEnd() {
        let target = newestEndOriginY
        collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: target), animated: true)
        // After the call: a new animation stops the running one, and UIKit
        // reports the end of that one at once. A flag set before would be
        // false while the new animation runs, and a message that arrives then
        // would stay behind the composer. From the offset: an animation that
        // starts has not moved it yet. Off the window, or at the target, UIKit
        // moves at once with no later report, so the flag must be false.
        isScrollingToNewestEnd = originY != target
    }
}
