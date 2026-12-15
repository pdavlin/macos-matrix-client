import Models
import SwiftUI
import UIKit

/// The toolbar button that picks the list filter (MATRIX-247): Inbox,
/// Unread (MATRIX-290), Low Priority, and (MATRIX-248) Archived and
/// Snoozed. The icon fills while the list shows a filter other than the
/// Inbox.
///
/// MATRIX-290: a tap shows the choices. A long-press shows Unread at once,
/// with a haptic, and a long-press while Unread shows returns to the Inbox
/// (`ChatListFilter.iosLongPressChoice`).
///
/// The button is not a SwiftUI `Menu`. A menu control presents its menu
/// when the touch starts (UIKit's `UIBarButtonItem(image:menu:)`: "will
/// present the menu immediately when touched"), so a long-press on it
/// always opens the menu too. `Menu(primaryAction:)` is the reverse rule:
/// a tap runs the action and a long-press opens the menu. So a `UIButton`
/// gets the touches (`RoomListFilterButton`). A tap is its primary action,
/// which shows the choices in a popover with menu rows
/// (`RoomListFilterChoices`). A long-press recognizer on the button cancels
/// the button's touches when it recognizes (`cancelsTouchesInView`), so a
/// long-press never also counts as a tap and never opens the popover.
struct RoomListFilterMenu: View {
    let filter: Binding<ChatListFilter>

    @State private var showsChoices = false
    /// Counts the long-presses: each one plays the haptic.
    @State private var longPresses = 0

    var body: some View {
        let shown = filter.wrappedValue
        RoomListFilterButton(
            systemImage: shown == .inbox
                ? "line.3.horizontal.decrease.circle"
                : "line.3.horizontal.decrease.circle.fill",
            value: shown.title,
            longPressName: "Show \(shown.iosLongPressChoice.title)",
            tap: { showsChoices = true },
            longPress: pickLongPressChoice
        )
        .popover(isPresented: $showsChoices) {
            RoomListFilterChoices(selection: shown) { choice in
                showsChoices = false
                filter.wrappedValue = choice
            }
            .presentationCompactAdaptation(.popover)
        }
        .sensoryFeedback(.selection, trigger: longPresses)
        #if DEBUG
            .roomListFixtureLaunchAction("-RoomListFixtureFilter") { showsChoices = true }
        #endif
    }

    private func pickLongPressChoice() {
        showsChoices = false
        filter.wrappedValue = filter.wrappedValue.iosLongPressChoice
        longPresses += 1
    }
}

/// The filter button's touches (MATRIX-290): a tap and a long-press, each
/// with its own action. See `RoomListFilterMenu`.
struct RoomListFilterButton: UIViewRepresentable {
    let systemImage: String
    /// The shown filter, for VoiceOver.
    let value: String
    /// The VoiceOver action that does what a long-press does.
    let longPressName: String
    let tap: @MainActor () -> Void
    let longPress: @MainActor () -> Void

    /// The minimum touch target. A larger symbol (Dynamic Type) makes the
    /// button larger.
    static let minimumSide: CGFloat = 44

    func makeUIView(context _: Context) -> RoomListFilterUIButton {
        RoomListFilterUIButton()
    }

    func updateUIView(_ button: RoomListFilterUIButton, context _: Context) {
        button.configuration?.image = UIImage(systemName: systemImage)
        button.accessibilityValue = value
        button.onTap = tap
        button.onLongPress = longPress
        button.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: longPressName) { [weak button] _ in
                button?.performLongPress()
                return button != nil
            },
        ]
    }

    func sizeThatFits(_: ProposedViewSize, uiView button: RoomListFilterUIButton, context _: Context) -> CGSize? {
        let fitting = button.intrinsicContentSize
        return CGSize(width: max(fitting.width, Self.minimumSide), height: max(fitting.height, Self.minimumSide))
    }
}

/// The filter button's `UIButton` (MATRIX-290): its primary action is the
/// tap, and a long-press recognizer on it runs the long-press.
final class RoomListFilterUIButton: UIButton {
    var onTap: (@MainActor () -> Void)?
    var onLongPress: (@MainActor () -> Void)?

    /// The long-press recognizer. It cancels the button's touches when it
    /// recognizes, so the button sends no primary action for the same
    /// touch.
    let longPressRecognizer = UILongPressGestureRecognizer()

    init() {
        var configuration = UIButton.Configuration.plain()
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .body, scale: .large)
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .zero
        super.init(frame: .zero)
        self.configuration = configuration
        accessibilityLabel = "Filter"
        accessibilityIdentifier = "chatListFilterMenu"
        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .primaryActionTriggered)
        longPressRecognizer.cancelsTouchesInView = true
        longPressRecognizer.addTarget(self, action: #selector(longPressChanged(_:)))
        addGestureRecognizer(longPressRecognizer)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Runs the long-press action. The recognizer calls it once, when the
    /// press is long enough; VoiceOver's custom action calls it too.
    func performLongPress() {
        onLongPress?()
    }

    @objc private func longPressChanged(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        performLongPress()
    }
}

/// The filter choices in the popover (MATRIX-290), as menu rows: a check
/// mark at the shown filter, the title, and the filter's icon. The rows
/// scroll when they do not fit (large Dynamic Type, iPhone landscape).
///
/// The width follows the rows (`RoomListFilterChoicesWidth`), so a larger
/// text size makes the popover wider, up to the width the popover gets on
/// the screen. At the accessibility text sizes the rows have no icon and
/// the check mark stops growing, so the title gets the row's width and wraps
/// between words. The tests hold this for the largest text size with Bold
/// Text down to an offer of 300 points (a 320-point screen). In less width,
/// a word wider than the row still breaks.
struct RoomListFilterChoices: View {
    let selection: ChatListFilter
    let pick: (ChatListFilter) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        RoomListFilterChoicesWidth {
            ViewThatFits(in: .vertical) {
                rows
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    rows
                }
            }
        }
        .accessibilityIdentifier("chatListFilterChoices")
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(ChatListFilter.iosChoices) { choice in
                if choice != ChatListFilter.iosChoices.first {
                    Divider()
                }
                Button {
                    pick(choice)
                } label: {
                    HStack(spacing: 10) {
                        RoomListFilterCheckMark()
                            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                            .opacity(choice == selection ? 1 : 0)
                            .accessibilityHidden(true)
                        Text(choice.title)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !dynamicTypeSize.isAccessibilitySize {
                            Image(systemName: choice.systemImage)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(choice == selection ? .isSelected : [])
                .accessibilityIdentifier("chatListFilterChoice-\(choice.rawValue)")
            }
        }
    }
}

/// The check mark of a filter choice, in a column that scales with the text
/// size of its environment.
private struct RoomListFilterCheckMark: View {
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 18

    var body: some View {
        Image(systemName: "checkmark")
            .font(.body.weight(.semibold))
            .frame(width: width)
    }
}

/// The width of the filter choices (MATRIX-290): the width of the rows
/// with each title on one line, at least a menu's width, and at most the
/// width that the popover offers. In less width than that, the titles wrap
/// (`RoomListFilterChoices` says when a word breaks).
struct RoomListFilterChoicesWidth: Layout {
    /// The narrowest width: a menu's width at the default text size.
    static let minimumWidth: CGFloat = 250

    /// The width for rows that want `ideal` when the popover offers
    /// `available`. Nil: no limit, as when the popover asks for its ideal
    /// size.
    static func width(ideal: CGFloat, available: CGFloat?) -> CGFloat {
        let wanted = max(ideal, minimumWidth)
        guard let available else { return wanted }
        return min(wanted, available)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let rows = subviews.first else { return .zero }
        let ideal = rows.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height)).width
        let width = Self.width(ideal: ideal, available: proposal.width)
        let height = rows.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
