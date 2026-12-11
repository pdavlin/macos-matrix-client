import Core
import MatrixRustSDK
import Models
import OSLog
import SwiftUI
import UI
import UIKit

// MATRIX-252: edit and delete of own messages on iOS. The long-press menu
// takes Edit and Delete from the shared action model. Edit sets the shared
// `LiveTimeline.pendingComposerEdit` (`requestEdit(of:)`), and the composer
// saves through `LiveTimeline.edit(_:with:)`. Delete sets the shared
// `LiveTimeline.pendingRedaction` (`requestRedaction(of:isOwn:)`), and the
// confirmation calls `LiveTimeline.confirmRedaction(_:reason:)`. These are
// the Mac's paths (MATRIX-109, MATRIX-110).

/// The Edit and Delete entries of the iOS long-press menu (MATRIX-252).
///
/// The shared action model decides them, as it decides the Mac right-click
/// menu (`MessageActionModel`, surface `.contextMenu`):
/// - Edit: an own message that the SDK marks editable, with content the
///   composer can edit (`MessageActionSubject.isEditable`). A bridge that
///   cannot take an edit makes the SDK say no, as on the Mac.
/// - Delete: a message the power levels let the account redact. The iOS
///   fence takes own messages only, so the row gives the model the
///   permission's own part (`MessageRedactPermission.ownMessagesOnly`).
enum TimelineEditMenu {
    /// - Parameter subject: the message, with the own part of the room's
    ///   redact permission.
    /// - Returns: the enabled edit actions, in menu order: `.edit`, then
    ///   `.redact`.
    static func actions(for subject: MessageActionSubject) -> [MessageAction] {
        MessageActionModel.items(for: subject, on: .contextMenu)
            .filter { $0.isEnabled && ($0.action == .edit || $0.action == .redact) }
            .map(\.action)
    }
}

/// One action of the long-press menu as a button with the shared title and
/// icon (MATRIX-245, MATRIX-252). Delete is destructive, so the system draws
/// it in red.
struct TimelineMenuActionButton: View {
    let action: MessageAction
    let perform: @MainActor (MessageAction) -> Void

    var body: some View {
        Button(
            UI.MessageActionPresentation.title(of: action),
            systemImage: UI.MessageActionPresentation.systemImage(of: action) ?? "arrowshape.turn.up.left",
            role: action == .redact ? .destructive : nil
        ) {
            perform(action)
        }
    }
}

/// "Unfollow Thread" or "Follow Thread" in the long-press menu of a thread
/// root (MATRIX-286), by the last known state (`ThreadFollowMenuRule`). It
/// reads the store's observable states, so the item changes when a read
/// arrives. The change goes through `ThreadFollowStore`, as the thread
/// screen's bell does.
struct TimelineThreadFollowButton: View {
    let root: String
    let room: MatrixRustSDK.Room

    var body: some View {
        let store = ThreadFollowStore.shared
        let isFollowed = store.menuStates.states.isFollowed(root)
        if let control = ThreadFollowMenuRule.control(isFollowed: isFollowed, support: store.support) {
            Button(control.title, systemImage: control.follows ? "bell" : "bell.slash") {
                Logger.timelineIOS.info("thread \(root, privacy: .public): \(control.title, privacy: .public) from the menu")
                let room = room
                Task { await store.setFollow(root, follow: control.follows, room: room) }
            }
        }
    }

    /// Reads the state of the thread of `root` for the menu, at most once
    /// for each `ThreadFollowKnownStates.lifetime`. A row with a thread chip
    /// calls it when it shows.
    static func refresh(root: String?, room: MatrixRustSDK.Room?) async {
        guard let root, let room else { return }
        await ThreadFollowStore.shared.refreshMenuState(root, room: room)
    }
}

/// The Copy action of a message's context menu.
struct TimelineCopyButton: View {
    let text: String

    var body: some View {
        Button("Copy", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = text
        }
    }
}

/// The delete confirmation of one timeline (MATRIX-252), and the alert when
/// the delete fails. The iOS twin of the Mac `TimelineActionSheets`.
///
/// The Mac asks once in a sheet, with an optional reason, and Cancel is its
/// default button. iOS asks once in a confirmation dialog: the question and
/// the note of the Mac sheet, a destructive Delete, and Cancel. The dialog
/// has no reason field: the iOS fence deletes own messages only, and a
/// reason is a moderator's note. A Delete sends no reason.
///
/// The request lives on the timeline, not in a row, because a cell is
/// recycled or reconfigured at any update.
///
/// MATRIX-280: a merged chat passes every member timeline. The dialog shows
/// the request of the member that holds one, and its Delete goes to that
/// member room. The alert shows the failure of the member that has one.
struct TimelineRedactionConfirmation: ViewModifier {
    let timelines: [LiveTimeline]

    /// The member timeline with a delete request, or nil.
    private var timeline: LiveTimeline? {
        timelines.first { $0.pendingRedaction != nil }
    }

    /// The member timeline with a failed delete, or nil.
    private var failed: LiveTimeline? {
        timelines.first { $0.redactionFailure != nil }
    }

    func body(content: Content) -> some View {
        let timeline = timeline
        let failed = failed
        return content
            .confirmationDialog(
                UI.MessageRedactionSheet.title,
                isPresented: Binding(
                    get: { timeline?.pendingRedaction != nil },
                    set: { if !$0 { timeline?.cancelRedaction() } }
                ),
                titleVisibility: .visible,
                presenting: timeline?.pendingRedaction
            ) { request in
                // The Mac sheet's button.
                Button("Delete", role: .destructive) {
                    timeline?.confirmRedaction(request, reason: "")
                }
                Button("Cancel", role: .cancel) {
                    timeline?.cancelRedaction()
                }
            } message: { request in
                Text(UI.MessageRedactionSheet.explanation(isOwn: request.isOwn))
            }
            .alert(
                "Could not delete the message",
                isPresented: Binding(
                    get: { failed?.redactionFailure != nil },
                    set: { if !$0 { failed?.redactionFailure = nil } }
                ),
                presenting: failed?.redactionFailure
            ) { _ in
                Button("OK") { failed?.redactionFailure = nil }
            } message: { failure in
                Text(failure)
            }
    }
}

extension View {
    /// Adds the delete confirmation of `timelines` (MATRIX-252): one room's
    /// timeline, or a merged chat's member timelines (MATRIX-280).
    func timelineRedactionConfirmation(timelines: [LiveTimeline]) -> some View {
        modifier(TimelineRedactionConfirmation(timelines: timelines))
    }
}
