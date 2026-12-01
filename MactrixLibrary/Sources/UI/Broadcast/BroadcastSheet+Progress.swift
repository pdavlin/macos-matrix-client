import Models
import SwiftUI
import Tokens

// The progress step and the target list of `BroadcastSheet` (MATRIX-168),
// with the upload line of an image broadcast (MATRIX-177).

// MARK: - Progress

extension BroadcastSheet {
    @ViewBuilder var progress: some View {
        let summary = summary

        messagePreview

        VStack(alignment: .leading, spacing: 4) {
            uploadLine
            Text(progressLine(summary))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            if phase == .finished {
                Text("A message that fails later shows Retry in its chat. Sent messages cannot be recalled here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        targetList(selectedTargets, rows: .status)

        HStack {
            if phase == .finished, summary.failed > 0 {
                Button("Retry Failed", action: actions.retryFailed)
            }
            Spacer()
            if case .uploadFailed = phase {
                Button("Close", action: actions.close)
                Button("Retry Upload", action: actions.retryUpload)
                    .keyboardShortcut(.defaultAction)
            } else if isActive {
                Button("Stop", action: actions.stop)
                    .disabled(phase == .stopping)
            } else {
                Button("Done", action: actions.close)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// The shared upload before the first send (MATRIX-177): in flight, or
    /// failed with the reason. Nothing in another phase.
    @ViewBuilder var uploadLine: some View {
        switch phase {
        case .uploading:
            HStack(spacing: 8) {
                spinner
                Text("Uploading the image…")
            }
            .accessibilityElement(children: .combine)
        case let .uploadFailed(reason):
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("The image upload failed. No chat got the message.")
                        .fixedSize(horizontal: false, vertical: true)
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .accessibilityElement(children: .combine)
        case .idle, .running, .stopping, .finished:
            EmptyView()
        }
    }

    func progressLine(_ summary: BroadcastSummary) -> String {
        switch phase {
        case .uploading, .uploadFailed:
            return "Sent: 0 of \(summary.total)"
        case .idle, .running:
            return "Sending: \(summary.completed) of \(summary.total)"
        case .stopping:
            return "Stopping after the current chat: \(summary.completed) of \(summary.total)"
        case .finished:
            var parts = ["\(summary.sent) sent"]
            if summary.failed > 0 {
                parts.append("\(summary.failed) failed")
            }
            if summary.notSent > 0 {
                parts.append("\(summary.notSent) not sent")
            }
            return parts.joined(separator: " · ")
        }
    }

    func failureReason(of target: BroadcastTarget) -> String? {
        if case let .failed(reason) = states[target.id] {
            return reason
        }
        return nil
    }

    @ViewBuilder
    func status(of target: BroadcastTarget) -> some View {
        switch states[target.id] ?? .waiting {
        case .waiting:
            Text(phase == .finished ? "Not sent" : "Waiting")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .sending:
            spinner
                .accessibilityLabel("Sending")
        case .sent:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: Self.statusSize))
                .foregroundStyle(.green)
                .accessibilityLabel("Sent")
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: Self.statusSize))
                .foregroundStyle(.orange)
                .accessibilityLabel("Failed")
        }
    }

    @ViewBuilder var spinner: some View {
        if usesStaticProgressIndicators {
            // Snapshot-only: a ring drawn with SwiftUI shapes, at the small
            // spinner's 16 pt (see `RecoveryKeyEntrySheet`).
            Circle()
                .trim(from: 0, to: 0.5)
                .stroke(.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: Self.statusSize, height: Self.statusSize)
        } else {
            ProgressView()
                .controlSize(.small)
        }
    }

    // MARK: - Target list

    /// What a row of the target list shows next to the chat.
    enum RowKind {
        /// A checkbox: the compose step.
        case check
        /// Nothing: the review step.
        case plain
        /// The send state: the progress step.
        case status
    }

    @ViewBuilder
    func row(_ target: BroadcastTarget, kind: RowKind) -> some View {
        switch kind {
        case .check:
            checkRow(target)
        case .plain:
            HStack(spacing: 8) {
                identity(of: target)
                Spacer(minLength: 8)
            }
        case .status:
            HStack(alignment: .center, spacing: 8) {
                identity(of: target, reason: failureReason(of: target))
                Spacer(minLength: 8)
                status(of: target)
            }
        }
    }

    /// The avatar and the title of a target, with the failure reason under
    /// the title.
    func identity(of target: BroadcastTarget, reason: String? = nil) -> some View {
        // The network badge scales with the avatar, but on this 24 pt avatar
        // it would cover most of the face (as in the label sheet).
        var avatarModel = target.row
        avatarModel.network = nil
        avatarModel.account = nil
        avatarModel.additionalNetworks = []
        avatarModel.memberBadges = []
        return HStack(spacing: 8) {
            ChatListAvatar(model: avatarModel, size: LabelToken.sheetAvatarSize, imageLoader: imageLoader)
            VStack(alignment: .leading, spacing: 1) {
                Text(target.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The scrollable list of targets. Opaque content: no glass here
    /// (hard rule 2).
    func targetList(_ shown: [BroadcastTarget], rows: RowKind) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { target in
                    row(target, kind: rows)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                }
            }
            .padding(.vertical, 4)
        }
        .frame(maxHeight: Self.listMaxHeight)
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
    }
}
