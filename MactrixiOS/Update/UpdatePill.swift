import Models
import SwiftUI

/// Tells that TestFlight has a newer build (MATRIX-320). A tap opens Round's
/// page in TestFlight.
///
/// It is in the bar under the chat list (`RoomListMessages`), so it takes its
/// space from the list and covers no row and no other message. It is on the
/// system's glass, as the toolbar under it. Its buttons have no glass of their
/// own, and with Reduce Transparency the system makes the glass opaque.
struct UpdatePill: View {
    let build: TestFlightBuild
    let update: @MainActor () -> Void
    let close: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    /// The smallest side of a touch area.
    private static let touchSize: CGFloat = 44

    var body: some View {
        HStack(spacing: 4) {
            Button(action: update) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Update available")
                            .fontWeight(.medium)
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text("Build \(build.text)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            // No width for it at the trailing side.
                            if typeSize.isAccessibilitySize { action }
                        }
                    }
                    if !typeSize.isAccessibilitySize { action }
                }
                .padding(.vertical, 6)
                .frame(minHeight: Self.touchSize)
                .contentShape(.rect)
            }
            .accessibilityLabel("Update available, build \(build.text)")
            .accessibilityInputLabels(["Update"])
            .accessibilityHint("Opens TestFlight")
            .accessibilityIdentifier("updateButton")
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: Self.touchSize, minHeight: Self.touchSize)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Close")
            .accessibilityHint("Hides the update for 4 hours")
            .accessibilityIdentifier("closeUpdateButton")
        }
        .buttonStyle(.plain)
        .font(.subheadline)
        .padding(.leading, 20)
        .padding(.trailing, 4)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 28))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }

    private var action: some View {
        Text("Update")
            .fontWeight(.semibold)
            .foregroundStyle(.tint)
    }
}
