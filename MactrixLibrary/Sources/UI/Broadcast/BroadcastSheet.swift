import Models
import SwiftUI
import Tokens
import UniformTypeIdentifiers

/// The step the broadcast sheet shows (MATRIX-168).
public enum BroadcastSheetStep: Equatable, Sendable {
    /// The text field and the target checklist.
    case compose
    /// The message, the count, and the explicit send button.
    case review
    /// The run: in progress, or finished.
    case progress
}

/// What the broadcast sheet asks its owner to do.
public struct BroadcastSheetActions {
    /// Opens the review step.
    public var review: () -> Void
    /// Goes back to the compose step.
    public var back: () -> Void
    /// Starts the sends. Only the review step calls it.
    public var send: () -> Void
    /// Stops the run after the send in flight.
    public var stop: () -> Void
    /// Sends again to the failed targets.
    public var retryFailed: () -> Void
    /// Closes the sheet: Cancel, Done, or Escape.
    public var close: () -> Void
    /// Opens the file picker for the image (MATRIX-177).
    public var pickImage: () -> Void
    /// Takes a dropped image or image file (MATRIX-177). Returns true if
    /// the drop holds one.
    public var dropImage: ([NSItemProvider]) -> Bool
    /// Tries the shared image upload again (MATRIX-177).
    public var retryUpload: () -> Void

    public init(
        review: @escaping () -> Void = {},
        back: @escaping () -> Void = {},
        send: @escaping () -> Void = {},
        stop: @escaping () -> Void = {},
        retryFailed: @escaping () -> Void = {},
        close: @escaping () -> Void = {},
        pickImage: @escaping () -> Void = {},
        dropImage: @escaping ([NSItemProvider]) -> Bool = { _ in false },
        retryUpload: @escaping () -> Void = {}
    ) {
        self.review = review
        self.back = back
        self.send = send
        self.stop = stop
        self.retryFailed = retryFailed
        self.close = close
        self.pickImage = pickImage
        self.dropImage = dropImage
        self.retryUpload = retryUpload
    }
}

/// The broadcast sheet (MATRIX-168; contract §11, 2026-11-16): one text
/// message to each chat the rail filter shows.
///
/// Three steps in one sheet. Compose: the source line ("All 132 chats of
/// DevObsessed", MATRIX-172), the text, and the target checklist. If chats
/// are missing from the targets, the compose and the review steps say how
/// many and why.
/// Review: the message, "This sends one message to N chats. It cannot be
/// recalled.", and the send button; above
/// `BroadcastConfirmation.typedCountThreshold` targets the user types the
/// count. Progress: each target as waiting, sending, sent, or failed, with
/// Stop while the run is active, and the summary, Retry Failed, and Done
/// when it ended.
///
/// MATRIX-177: the compose step takes one image (Add Image, a paste, or a
/// drop), and the text becomes its optional caption. The review step shows
/// a thumbnail and the caption. Before the first send, the progress step
/// can show the shared upload: in flight (with Stop), or failed (with
/// Retry Upload).
///
/// The view makes no SDK call and holds no state: the owner holds the draft
/// and the `BroadcastRun`.
///
/// Usage:
/// ```swift
/// BroadcastSheet(filterName: "Work", targets: targets, gap: gap, draft: $draft, typedCount: $typedCount,
///                step: step, states: run?.states ?? [:], phase: run?.phase ?? .idle,
///                imageLoader: client, actions: actions)
/// ```
public struct BroadcastSheet: View {
    let filterName: String
    let targets: [BroadcastTarget]
    let gap: BroadcastTargetGap?
    @Binding var draft: BroadcastDraft
    @Binding var typedCount: String
    let step: BroadcastSheetStep
    let states: [String: BroadcastTargetState]
    let phase: BroadcastRun.Phase
    let imageLoader: ImageLoader?
    let imageNotice: String?
    let actions: BroadcastSheetActions

    /// The types a drop on the compose step can hold: an image file, or
    /// image data (MATRIX-177).
    public static let droppableTypes: [UTType] = [.fileURL] + PastedImage.readableTypes

    /// Set by snapshot tests to swap the indeterminate spinner for a static
    /// substitute. Production never sets it.
    @Environment(\.usesStaticProgressIndicators) var usesStaticProgressIndicators

    private static let width: CGFloat = 460
    static let listMaxHeight: CGFloat = 264
    static let statusSize: CGFloat = 16

    /// - Parameters:
    ///   - filterName: The label's or the space's name.
    ///   - targets: Every target of the filter, in sidebar order.
    ///   - gap: What is known to be missing from `targets` (MATRIX-172).
    ///     Nil for a complete list.
    ///   - draft: The text and the checked targets.
    ///   - typedCount: The content of the review step's count field.
    ///   - step: The step to show.
    ///   - states: The run's target states, by target ID. Empty before a run.
    ///   - phase: The run's phase. `.idle` before a run.
    ///   - imageLoader: Loads the avatars.
    ///   - imageNotice: Why the last image the user gave was not taken
    ///     (MATRIX-177), or nil.
    ///   - actions: What the buttons do.
    public init(
        filterName: String,
        targets: [BroadcastTarget],
        gap: BroadcastTargetGap? = nil,
        draft: Binding<BroadcastDraft>,
        typedCount: Binding<String>,
        step: BroadcastSheetStep,
        states: [String: BroadcastTargetState] = [:],
        phase: BroadcastRun.Phase = .idle,
        imageLoader: ImageLoader?,
        imageNotice: String? = nil,
        actions: BroadcastSheetActions
    ) {
        self.imageNotice = imageNotice
        self.filterName = filterName
        self.targets = targets
        self.gap = gap
        self._draft = draft
        self._typedCount = typedCount
        self.step = step
        self.states = states
        self.phase = phase
        self.imageLoader = imageLoader
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Broadcast to \(filterName)", systemImage: "megaphone")
                .font(.title2)
                .bold()
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            switch step {
            case .compose: compose
            case .review: review
            case .progress: progress
            }
        }
        .padding(20)
        .sheetContentWidth(Self.width)
        .onDrop(of: Self.droppableTypes, isTargeted: nil) { providers in
            step == .compose && actions.dropImage(providers)
        }
        .cancelsOnExitCommand(step == .review ? actions.back : actions.close)
        .interactiveDismissDisabled(isActive)
    }

    // MARK: - Values

    var selectedTargets: [BroadcastTarget] {
        draft.selectedTargets(in: targets)
    }

    var isActive: Bool {
        phase == .uploading || phase == .running || phase == .stopping
    }

    var summary: BroadcastSummary {
        var summary = BroadcastSummary()
        for target in selectedTargets {
            switch states[target.id] ?? .waiting {
            case .sent: summary.sent += 1
            case .failed: summary.failed += 1
            case .waiting, .sending: summary.notSent += 1
            }
        }
        return summary
    }

    // MARK: - Source

    /// Where the targets come from (MATRIX-172): "All 132 chats of
    /// DevObsessed", and under it the gap, if the list has one.
    private var sourceLines: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(BroadcastTargetList(targets: targets, gap: gap).sourceLine(filterName: filterName))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            gapLine
        }
    }

    /// How many chats are missing and why. The compose step and the review
    /// step show it.
    @ViewBuilder private var gapLine: some View {
        if let gap {
            Label {
                Text(gap.line)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Compose

    @ViewBuilder private var compose: some View {
        sourceLines

        imageField

        TextField(draft.image == nil ? "Message" : "Caption (optional)", text: $draft.text, axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .lineLimit(3 ... 8)

        HStack {
            Text("\(selectedTargets.count) of \(targets.count) chats selected")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button("Select All") { draft.selectAll(targets) }
                .disabled(selectedTargets.count == targets.count)
            Button("Select None") { draft.selectNone() }
                .disabled(selectedTargets.isEmpty)
        }
        .controlSize(.small)

        targetList(targets, rows: .check)

        HStack {
            Spacer()
            Button("Cancel", action: actions.close)
            Button("Review…", action: actions.review)
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.canReview(targets: targets))
        }
    }

    func checkRow(_ target: BroadcastTarget) -> some View {
        let isSelected = draft.selectedIds.contains(target.id)
        return Button {
            draft.setSelected(!isSelected, id: target.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: Self.statusSize))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                identity(of: target)
                Spacer(minLength: 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(target.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// The image of the broadcast (MATRIX-177): its chip with a remove
    /// button, else the Add Image button. A paste or a drop adds one too.
    private var imageField: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image = draft.image {
                ComposerAttachmentChip(attachment: image) { draft.image = nil }
            } else {
                HStack(spacing: 8) {
                    Button("Add Image…", systemImage: "photo", action: actions.pickImage)
                    Text("or paste or drop one")
                        .foregroundStyle(.secondary)
                }
                .controlSize(.small)
            }
            if let imageNotice {
                Label {
                    Text(imageNotice)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: - Review

    @ViewBuilder private var review: some View {
        let count = selectedTargets.count
        let needsTypedCount = BroadcastConfirmation.needsTypedCount(targetCount: count)

        messagePreview

        Text(reviewLine(count: count))
            .fixedSize(horizontal: false, vertical: true)

        gapLine

        targetList(selectedTargets, rows: .plain)

        if needsTypedCount {
            HStack(spacing: 8) {
                Text("To confirm, type the number of chats (\(String(count))):")
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Count", text: $typedCount)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .accessibilityLabel("Number of chats")
                    .frame(width: 72)
                    .multilineTextAlignment(.trailing)
            }
        }

        HStack {
            Button("Back", action: actions.back)
            Spacer()
            // Not the default button: Return never sends.
            Button(count == 1 ? "Send to 1 Chat" : "Send to \(count) Chats", action: actions.send)
                .disabled(!BroadcastConfirmation.isConfirmed(targetCount: count, typedCount: typedCount))
        }
    }

    /// "This sends one message to 3 chats. It cannot be recalled."
    private func reviewLine(count: Int) -> String {
        let chats = count == 1 ? "1 chat" : "\(count) chats"
        let item = draft.image == nil ? "message" : "image"
        return "This sends one \(item) to \(chats). It cannot be recalled."
    }

    /// The message as it goes out, quoted: the text, or the image thumbnail
    /// with the caption under it (MATRIX-177).
    var messagePreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let image = draft.image {
                BroadcastImageThumbnail(attachment: image)
            }
            if !draft.outgoingText.isEmpty {
                Text(draft.outgoingText)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The thumbnail of a broadcast image in the review and the progress steps
/// (MATRIX-177): the measured thumbnail, else the chip preview, else an
/// icon. The filename shows under it.
struct BroadcastImageThumbnail: View {
    let attachment: ComposerAttachment

    private static let maxHeight: CGFloat = 120
    private static let maxWidth: CGFloat = 240

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let image {
                    image
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "photo")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                        .frame(width: Self.maxHeight, height: Self.maxHeight * 2 / 3)
                }
            }
            .frame(maxWidth: Self.maxWidth, maxHeight: Self.maxHeight, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)
            Text(attachment.filename)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Image \(attachment.filename)"))
    }

    private var image: Image? {
        let measurement = attachment.measurement
        guard let data = (measurement?.thumbnail ?? measurement?.preview)?.data,
              let platformImage = PlatformImage(data: data)
        else { return nil }
        #if canImport(AppKit)
            return Image(nsImage: platformImage)
        #else
            return Image(uiImage: platformImage)
        #endif
    }
}
