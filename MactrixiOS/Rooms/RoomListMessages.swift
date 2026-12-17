import Models
import SwiftUI

/// Puts the messages in the bar under the chat list (MATRIX-299).
struct RoomListMessageBar: ViewModifier {
    let runner: RoomListActionRunner
    let service: RoomListChatService
    let sync: RoomListSync?
    /// Whether the search field is open: the pill is for the chat list only.
    let isSearching: Bool

    @Environment(\.testFlightUpdates) private var updates
    @Environment(\.verticalSizeClass) private var heightClass

    func body(content: Content) -> some View {
        // An iPhone in landscape has no height for it. Settings has the build.
        let showsPill = updates?.showsPill == true && !isSearching && heightClass != .compact
        let updates = showsPill ? updates : nil
        content
            // No spacing, so an empty bar takes no space.
            .safeAreaBar(edge: .bottom, spacing: 0) {
                RoomListMessages(runner: runner, service: service, sync: sync, updates: updates)
            }
            // MATRIX-320: the system has no edge effect for a bar with only
            // glass, and the rows would be visible behind the pill's text.
            .scrollEdgeEffectStyle(updates == nil ? nil : .hard, for: .bottom)
    }
}

/// The messages under the chat list (MATRIX-299): the pill for a newer build
/// (MATRIX-320), the note with Undo after Archive or Snooze (MATRIX-306), then
/// one line with a failure or, without a failure, the sync state.
///
/// The note and the line are plain text in the list's bottom bar
/// (`safeAreaBar`). The bar has no glass, only the pill has: the system's
/// scroll edge effect makes the rows faint behind the bar and the toolbar. The sync
/// line stays next to the toolbar, so it does not move when a note comes.
struct RoomListMessages: View {
    let runner: RoomListActionRunner
    let service: RoomListChatService
    let sync: RoomListSync?
    /// The TestFlight updates while the pill shows, else nil.
    var updates: TestFlightUpdates?

    /// The largest text of the bar, as for the composer's reply bar
    /// (MATRIX-301). With larger text, two messages cover the list.
    private static let largestText = DynamicTypeSize.accessibility2

    var body: some View {
        VStack(spacing: 0) {
            if let updates, let build = updates.available {
                UpdatePill(
                    build: build,
                    update: { Task { await TestFlightPage.show() } },
                    close: updates.closePill
                )
                .transition(.opacity)
            }
            if let note = runner.undoNote {
                RoomListMessageLine(button: .init(title: "Undo", identifier: "undoButton", action: undo)) {
                    Text(note.notice.message)
                        .lineLimit(2)
                }
                .accessibilityIdentifier("undoNote")
                .transition(.opacity)
            }
            if let sync {
                RoomListSyncLine(sync: sync, actionFailure: runner.failure?.notice.message)
            }
        }
        .dynamicTypeSize(...Self.largestText)
        .animation(.easeOut(duration: 0.2), value: runner.undoNote?.notice.id)
        .animation(.easeOut(duration: 0.2), value: updates?.available)
    }

    private func undo() {
        Task { await runner.undo(service: service) }
    }
}

/// One message of the bar: its text at the leading side and its button at
/// the trailing side, in line with the rows of the list. At the
/// accessibility text sizes the button is under the text.
struct RoomListMessageLine<Message: View>: View {
    struct Button {
        let title: LocalizedStringKey
        let identifier: String
        let action: @MainActor () -> Void
    }

    var button: Button?
    @ViewBuilder let message: Message

    @Environment(\.dynamicTypeSize) private var typeSize

    /// The smallest height of a touch area.
    private static var touchHeight: CGFloat {
        44
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            message
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let button {
                SwiftUI.Button(action: button.action) {
                    Text(button.title)
                        .fontWeight(.semibold)
                        .frame(minHeight: Self.touchHeight)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier(button.identifier)
            }
        }
        .font(.subheadline)
        .frame(minHeight: Self.touchHeight)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
    }
}
