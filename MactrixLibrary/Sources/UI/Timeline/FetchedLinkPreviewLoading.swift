import Foundation
import Models
import SwiftUI

public extension View {
    /// Reads the fetched link previews of `links` while this row shows
    /// (MATRIX-341), on the Mac and on iOS. A measured row runs no task
    /// (MATRIX-220), so only a drawn row reads a page. The task's cancel,
    /// when the row goes, ends the want, and a read that still waits for
    /// its turn then does not run.
    ///
    /// Put it on a view that the row always draws: a row with no card yet
    /// draws no card view.
    func showsFetchedLinkPreviews(_ links: [URL], store: FetchedLinkPreviewStore = .shared) -> some View {
        task(id: links, priority: .utility) {
            await store.show(links)
        }
    }
}
