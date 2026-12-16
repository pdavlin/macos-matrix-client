import SwiftUI
import UI

/// The chat list's shape while the rows load (MATRIX-297): a section of
/// redacted rows with the metrics of the real rows. No text, no spinner, and
/// no motion. The launch restore and the first load both show it, so they
/// look like one state.
///
/// A section of the chat list, not a second list over it: the navigation
/// bar's large title is in the list's scroll view, so a second list took the
/// title with it when it faded out.
///
/// VoiceOver reads one element, the header: "Loading chats".
struct RoomListPlaceholder: View {
    /// A row: an ID, and a title that gives the bar its width.
    private struct Row: Identifiable {
        let id: Int
        let title: String
    }

    /// Enough rows for the tallest screen, the 13-inch iPad in portrait.
    private static let rows: [Row] = {
        let lengths = [13, 8, 17, 11, 21, 9, 15, 12]
        return (0 ..< 40).map { Row(id: $0, title: String(repeating: "n", count: lengths[$0 % lengths.count])) }
    }()

    var body: some View {
        Section {
            ForEach(Self.rows) { row in
                // A link, for the disclosure mark of the real rows.
                // Disabled, so a tap on the cell opens nothing.
                NavigationLink(value: "") {
                    RoomListPlaceholderRow(title: row.title)
                }
                .disabled(true)
                .accessibilityHidden(true)
            }
        } header: {
            Text(verbatim: "nnnnnnnn")
                .redacted(reason: .placeholder)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading chats")
                .accessibilityIdentifier("roomListLoading")
        }
    }
}

/// One placeholder row: the label, the title view, and the avatar size of
/// `UI.RoomRow`.
private struct RoomListPlaceholderRow: View {
    let title: String

    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 22

    var body: some View {
        Label {
            UI.RoomRowTitle(title: title, note: nil)
        } icon: {
            Circle()
                .fill(Color(.systemFill))
                .frame(width: avatarSize, height: avatarSize)
        }
        .redacted(reason: .placeholder)
    }
}
