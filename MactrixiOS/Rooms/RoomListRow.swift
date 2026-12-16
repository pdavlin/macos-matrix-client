import Models
import SwiftUI
import UI

/// One row of the iOS chat list (MATRIX-305, design C): the avatar with its
/// network badge, the name and the time, then up to two preview lines with
/// the unread mark at the trailing edge.
///
/// The preview keeps the height of two lines, so each row has one height
/// and the list does not jump when a preview changes.
///
/// At the accessibility text sizes the row stacks: the avatar, the time,
/// and the marks on one line, then the name and the preview at the full
/// width.
///
/// With the placeholder redaction, the avatar is a plain circle: the
/// launch's placeholder rows are this view (`RoomListPlaceholder`).
struct RoomListRow: View {
    let model: ChatListRowModel
    /// A favourite among the rows, at the accessibility text sizes.
    var showsFavouriteMark = false
    let imageLoader: (any UI.ImageLoader)?

    /// The avatar grows with the text, up to one and a half times.
    static func avatarSize(scale: CGFloat) -> CGFloat {
        44 * min(max(scale, 0.9), 1.5)
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                stacked
            } else {
                sideBySide
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showsFavouriteMark ? "\(model.accessibilityLabel), favorite" : model.accessibilityLabel)
        .accessibilityValue(model.spokenPreviewAndTime)
    }

    private var sideBySide: some View {
        HStack(spacing: 12) {
            avatar
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    title
                        .lineLimit(1)
                        .layoutPriority(1)
                    stateGlyphs
                    Spacer(minLength: 6)
                    time
                        .fixedSize()
                }
                HStack(alignment: .top, spacing: 8) {
                    preview
                        .lineLimit(2, reservesSpace: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    RoomListUnreadMark(model: model)
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                avatar
                time
                    .minimumScaleFactor(0.7)
                stateGlyphs
                Spacer(minLength: 0)
                RoomListUnreadMark(model: model)
            }
            title
                .lineLimit(2)
            if !model.previewLine.spokenText.isEmpty {
                preview
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var avatar: some View {
        RoomListAvatar(model: model, size: Self.avatarSize(scale: scale), imageLoader: imageLoader)
    }

    private var title: some View {
        Text(model.title)
            .font(.body)
            .fontWeight(model.unread.isUnread ? .semibold : .regular)
    }

    @ViewBuilder private var stateGlyphs: some View {
        if showsFavouriteMark {
            glyph("star.fill")
        }
        if model.unread.isMuted {
            glyph("bell.slash.fill")
        }
    }

    private func glyph(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.caption)
            .foregroundStyle(.secondary)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    @ViewBuilder private var time: some View {
        if let timestamp = model.timestamp {
            Text(timestamp)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var preview: some View {
        // An empty text reserves no lines.
        (model.previewLine.spokenText.isEmpty ? Text(verbatim: " ") : model.previewLine.text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

extension ChatListRowModel {
    /// The preview and the time, for VoiceOver: the value of a row's and a
    /// tile's element. The label has the name and the unread state.
    var spokenPreviewAndTime: String {
        [previewLine.spokenText, timestamp ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// The Mac's avatar (`UI.ChatListAvatar`), or a gray circle in a
/// placeholder.
struct RoomListAvatar: View {
    let model: ChatListRowModel
    let size: CGFloat
    let imageLoader: (any UI.ImageLoader)?

    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        if redactionReasons.contains(.placeholder) {
            Circle()
                .fill(Color(.systemFill))
                .frame(width: size, height: size)
        } else {
            ChatListAvatar(model: model, size: size, imageLoader: imageLoader)
        }
    }
}

/// The marks of a row or a tile: a red mark for a message that did not
/// send, "@" for a mention, and the unread count, gray for a muted chat. A
/// chat that is marked unread and has no count shows a dot.
struct RoomListUnreadMark: View {
    let model: ChatListRowModel

    @ScaledMetric(relativeTo: .caption) private var scaledSide: CGFloat = 20
    /// Increased in the selected row (iPad), which the system fills with the
    /// accent color.
    @Environment(\.backgroundProminence) private var backgroundProminence

    /// The side of a mark, at most twice the standard size.
    private var side: CGFloat {
        min(scaledSide, 40)
    }

    private var isProminent: Bool {
        backgroundProminence == .increased
    }

    private var color: Color {
        if isProminent { return .white }
        return model.unread.isMuted ? Color(.systemGray) : .accentColor
    }

    /// The color of the count and of "@", on `color`.
    private var textColor: Color {
        isProminent ? .accentColor : .white
    }

    static func isShown(for model: ChatListRowModel) -> Bool {
        model.hasSendFailure || model.unread.isUnread
    }

    var body: some View {
        if Self.isShown(for: model) {
            HStack(spacing: 4) {
                if model.hasSendFailure {
                    symbol("exclamationmark", color: .red, textColor: .white)
                }
                if model.unread.hasMention {
                    symbol("at", color: color, textColor: textColor)
                }
                if model.unread.count > 0 {
                    Text(UnreadCountCap.text(Int(clamping: model.unread.count)))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(textColor)
                        .padding(.horizontal, 6)
                        .frame(minWidth: side, minHeight: side)
                        .background(color, in: .capsule)
                } else if model.unread.isUnread, !model.unread.hasMention {
                    Circle()
                        .fill(color)
                        .frame(width: side * 0.6, height: side * 0.6)
                        .frame(height: side)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .fixedSize()
        }
    }

    private func symbol(_ name: String, color: Color, textColor: Color) -> some View {
        Image(systemName: name)
            .font(.caption.weight(.bold))
            .foregroundStyle(textColor)
            .frame(width: side, height: side)
            .background(color, in: .circle)
    }
}
