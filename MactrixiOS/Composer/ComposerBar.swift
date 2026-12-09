import Core
import Models
import SwiftUI
import UI

/// The bar under the iOS timeline (MATRIX-86): the reply preview, when there
/// is a reply target, or the edit preview in edit mode (MATRIX-252), above
/// the text field and the send button.
///
/// It sits on the standard bar material: it is navigation chrome, not
/// timeline content, so the glass rule allows it.
///
/// MATRIX-280: a merged chat's composer shows the member room it sends to
/// over the bars (`MergedComposerTargetRow`).
struct ComposerBar: View {
    let target: ComposerTarget
    let placeholder: String
    /// Raised to put the keyboard focus in the field (`ComposerTextView`).
    var focusRequest = 0
    /// The merged chat's composer session, or nil for a room's composer.
    var mergedSession: MergedComposerSession?
    /// Loads the account icons of the target picker's badges.
    var badgeImageLoader: (any UI.ImageLoader)?

    @State private var model = ComposerModel()
    /// Raised when an edit starts, so the keyboard comes up on the original
    /// text (MATRIX-252), as the Mac composer takes the focus.
    @State private var editFocusRequests = 0

    var body: some View {
        VStack(spacing: 0) {
            if let mergedSession {
                MergedComposerTargetRow(session: mergedSession)
                    .environment(\.chatBadgeImageLoader, badgeImageLoader)
            }
            if let edit = model.edit {
                ComposerEditPreview(previewText: edit.previewText) {
                    model.endEdit(target: target)
                }
                Divider()
            } else if let reply = target.reply {
                ComposerReplyPreview(reply: reply) {
                    target.cancelReply()
                }
                Divider()
            }
            HStack(alignment: .bottom, spacing: 8) {
                ComposerTextView(text: $model.text, placeholder: placeholder, focusRequest: focusRequest + editFocusRequests)
                    .overlay(alignment: .topLeading) {
                        if model.text.isEmpty {
                            Text(placeholder)
                                .foregroundStyle(.tertiary)
                                .padding(.vertical, 8)
                                .allowsHitTesting(false)
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
                Button {
                    Task { await model.send(to: target) }
                } label: {
                    Image(systemName: model.edit == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 32))
                        .symbolRenderingMode(.hierarchical)
                }
                .disabled(!model.canSend)
                .accessibilityLabel(model.edit == nil ? "Send" : "Save Edit")
                .accessibilityIdentifier("composerSend")
                .padding(.bottom, 2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.bar)
        .task(id: model.text) {
            // As the Mac composer: a notice on every non-empty change. The
            // SDK times it out, and sending clears it. A merged chat's
            // target also keeps its member while the field has text.
            await target.textDidChange(isEmpty: model.text.isEmpty)
        }
        // MATRIX-252: Edit in a message's long-press menu.
        .onChange(of: target.pendingEditId, initial: true) {
            if model.beginPendingEdit(from: target) {
                editFocusRequests += 1
            }
        }
        // A Reply chosen in edit mode ends the edit, as on the Mac.
        .onChange(of: target.reply?.id) {
            model.leaveEditForReply(target: target)
        }
        // MATRIX-179: the Songlink prompt before the send.
        .confirmationDialog(
            MusicLinkSendPrompt.Strings.title,
            isPresented: Binding(
                get: { model.musicLinkOffer != nil },
                set: { if !$0 { model.dismissMusicLinkOffer() } }
            ),
            titleVisibility: .visible,
            presenting: model.musicLinkOffer
        ) { offer in
            Button(MusicLinkSendPrompt.Strings.songLink) { choose(.songLink, for: offer) }
            Button(MusicLinkSendPrompt.Strings.asWritten) { choose(.asWritten, for: offer) }
            Button(MusicLinkSendPrompt.Strings.cancel, role: .cancel) { choose(.cancel, for: offer) }
        } message: { _ in
            Text(MusicLinkSendPrompt.Strings.message)
        }
    }
}

extension ComposerBar {
    private func choose(_ choice: MusicLinkSendChoice, for offer: OutboundMusicLinks) {
        Task { await model.chooseMusicLinkSend(choice, for: offer, to: target) }
    }
}

/// The reply target above the composer field, with a cancel button.
struct ComposerReplyPreview: View {
    let reply: ComposerReply
    let cancel: () -> Void

    var body: some View {
        ComposerPreviewBar(
            systemImage: "arrowshape.turn.up.left",
            title: "Replying to \(reply.senderName)",
            detail: reply.preview,
            cancelLabel: "Cancel reply",
            cancel: cancel
        )
        .accessibilityIdentifier("composerReplyPreview")
    }
}

/// The edit bar above the composer field (MATRIX-252): a pencil, "Editing
/// message", a one-line preview of the original text, and a cancel button.
/// The iOS twin of the Mac `UI.ComposerEditBar`, in the iOS reply bar's
/// layout. The cancel button takes the place of the Mac's Esc.
struct ComposerEditPreview: View {
    /// The original text on one line (`ComposerEdit.previewText`). An empty
    /// text, for example a media message with no caption, shows no preview
    /// line.
    let previewText: String
    let cancel: () -> Void

    var body: some View {
        ComposerPreviewBar(
            systemImage: "pencil",
            title: "Editing message",
            detail: previewText,
            cancelLabel: "Cancel editing",
            cancel: cancel
        )
        .accessibilityIdentifier("composerEditPreview")
    }
}

/// The layout of the bars above the composer field: an icon, a title, a
/// one-line detail, and a cancel button.
private struct ComposerPreviewBar: View {
    let systemImage: String
    let title: String
    let detail: String
    let cancelLabel: LocalizedStringKey
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.footnote.bold())
                if !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button(action: cancel) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel(cancelLabel)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
