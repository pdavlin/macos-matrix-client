import Core
import Foundation
import SwiftUI

/// The sync state the chat list shows (MATRIX-242), and the action of its
/// Retry button.
struct RoomListSync {
    /// The shared rule of the Mac sidebar's line (MATRIX-237).
    let line: SyncStatusLine
    /// MATRIX-297: whether the room list did not load yet in this launch.
    var isFirstLoad = false
    /// Whether sync ran in this launch (`MatrixClient.syncHasRun`).
    var syncHasRun = false
    /// Starts sync again: the MATRIX-237 restart path.
    let retry: @MainActor () async -> Void

    /// How long the first load shows no line.
    static let firstLoadGrace = Duration.seconds(5)

    /// Whether a first load that began to show at `start` passed the grace.
    static func firstLoadIsLong(start: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Bool {
        start.duration(to: now) >= firstLoadGrace
    }

    /// The line to show. MATRIX-297: a normal launch has no loader text, so
    /// the first load shows no line until `firstLoadGrace` ended, then
    /// "Connecting…", so a slow launch tells why the rows do not come.
    ///
    /// Until then the client's line does not help: it is `stopped` before
    /// the sync service exists, and `hidden` while the service runs, also
    /// when each of its requests fails. No network, a failed start, and a
    /// sync that ran and stopped show at once, with Retry.
    func shownLine(firstLoadIsLong: Bool) -> SyncStatusLine {
        guard isFirstLoad else { return line }
        switch line {
        case .stopped where syncHasRun:
            return line
        case .connecting, .stopped, .hidden:
            return firstLoadIsLong ? .connecting : .hidden
        case .offline, .error, .signedOut:
            return line
        }
    }

    /// MATRIX-304: whether "Connecting…" has Retry: in a long first load
    /// while the SDK reports that sync runs. A server that takes the requests
    /// and does not answer keeps the SDK in that state: it does not report
    /// "offline", and it sends the next request only after the last one timed
    /// out (60 seconds).
    func canRetryConnecting(firstLoadIsLong: Bool) -> Bool {
        isFirstLoad && firstLoadIsLong && line == .hidden
    }
}

/// What the line shows for each `SyncStatusLine`: the text and the symbol of
/// the Mac sidebar's line, and Retry where the Mac shows "Restart sync".
struct RoomListSyncLineContent {
    let title: LocalizedStringResource
    let systemImage: String
    let showsRetry: Bool

    /// Nil while sync runs: the list shows no line, as the Mac sidebar.
    init?(_ line: SyncStatusLine) {
        switch line {
        case .hidden:
            return nil
        case .connecting:
            title = "Connecting…"
            systemImage = "arrow.triangle.2.circlepath"
        case .stopped:
            title = "Sync stopped"
            systemImage = "wifi.slash"
        case .error:
            title = "Sync error"
            systemImage = "exclamationmark.triangle"
        case .offline:
            title = "Offline"
            systemImage = "wifi.slash"
        case .signedOut:
            title = "Logged out"
            systemImage = "wifi.slash"
        }
        showsRetry = line.canRestart
    }
}

/// The sync line at the bottom of the chat list (MATRIX-242).
///
/// Navigation chrome, not a row: the shell puts it in the list's bottom
/// safe-area inset, so the rows scroll under it. It draws nothing while sync
/// runs, and nothing for a first load of normal length (MATRIX-297).
struct RoomListSyncLine: View {
    let sync: RoomListSync
    /// MATRIX-305: the message of an action that failed. It shows in place
    /// of the line for a short time: with no network the line says "Offline".
    var actionFailure: String?

    @State private var isRetrying = false

    var body: some View {
        FirstLoadGrace(isFirstLoad: sync.isFirstLoad) { firstLoadIsLong in
            // A stack, so the timer also runs while there is no line.
            VStack(spacing: 0) {
                if let actionFailure {
                    failureLine(actionFailure)
                } else {
                    line(firstLoadIsLong: firstLoadIsLong)
                }
            }
        }
    }

    private func failureLine(_ text: String) -> some View {
        Label {
            // It can tell the reason too (MATRIX-306).
            Text(text)
                .lineLimit(6)
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .modifier(StatusCapsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("actionFailureLine")
    }

    @ViewBuilder
    private func line(firstLoadIsLong: Bool) -> some View {
        if let content = RoomListSyncLineContent(sync.shownLine(firstLoadIsLong: firstLoadIsLong)) {
            HStack(spacing: 12) {
                Label {
                    Text(content.title)
                } icon: {
                    Image(systemName: content.systemImage)
                }
                .foregroundStyle(.secondary)
                .lineLimit(1)

                if content.showsRetry || sync.canRetryConnecting(firstLoadIsLong: firstLoadIsLong) {
                    Button("Retry") {
                        Task {
                            isRetrying = true
                            defer { isRetrying = false }
                            await sync.retry()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(isRetrying)
                    .accessibilityIdentifier("syncRetryButton")
                }
            }
            .modifier(StatusCapsule())
            .accessibilityIdentifier("syncStatusLine")
        }
    }

    private struct StatusCapsule: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.subheadline)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
        }
    }
}
