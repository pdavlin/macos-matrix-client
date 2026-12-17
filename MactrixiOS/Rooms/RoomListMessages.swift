import Models
import SwiftUI

/// The messages under the chat list (MATRIX-299): the note with Undo after
/// Archive or Snooze (MATRIX-306), then one line with a failure or, without
/// a failure, the sync state.
///
/// They are plain text in the list's bottom bar (`safeAreaBar`). The bar has
/// no glass: the bottom toolbar under it is the one glass layer, and the
/// system's scroll edge effect makes the rows faint behind both. The sync
/// line stays next to the toolbar, so it does not move when a note comes.
struct RoomListMessages: View {
    let runner: RoomListActionRunner
    let service: RoomListChatService
    let sync: RoomListSync?

    /// The largest text of the bar, as for the composer's reply bar
    /// (MATRIX-301). With larger text, two messages cover the list.
    private static let largestText = DynamicTypeSize.accessibility2

    var body: some View {
        VStack(spacing: 0) {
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
