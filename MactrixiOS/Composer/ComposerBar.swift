import Core
import Models
import OSLog
import PhotosUI
import SwiftUI
import UI
import UIKit

/// The composer over the iOS timeline (MATRIX-86): the reply preview, when
/// there is a reply target, or the edit preview in edit mode (MATRIX-252),
/// above the text field and the send button.
///
/// MATRIX-301: it floats as Liquid Glass, and the messages scroll under it
/// (`ComposerGlassChrome`, `ConversationLayout`).
///
/// MATRIX-280: a merged chat's composer shows the member room it sends to
/// over the bars (`MergedComposerTargetRow`).
///
/// MATRIX-285: media send. The attach button's menu opens the photo picker
/// or the file picker, a paste into the field and a drop on the bar (iPad)
/// attach images and files, and the chips over the field show what goes.
/// The text becomes the caption.
///
/// MATRIX-251: the attach menu also opens the system camera, when the
/// device has one, and a photo or a video goes as a photo of the picker.
///
/// MATRIX-253: the draft loads when the bar appears, and saves after a
/// pause in typing, when the bar goes, and when the app goes to the
/// background (`ComposerModel+Draft`).
struct ComposerBar: View {
    let target: ComposerTarget
    let placeholder: String
    /// Raised to put the keyboard focus in the field (`ComposerTextView`).
    var focusRequest = 0
    /// The merged chat's composer session, or nil for a room's composer.
    var mergedSession: MergedComposerSession?
    /// Loads the account icons of the target picker's badges.
    var badgeImageLoader: (any UI.ImageLoader)?
    /// Whether the attach menu has the camera item (MATRIX-251): false on
    /// the simulator and on an iPad with no camera
    /// (`ComposerAttachSource.menuItems(cameraAvailable:)`).
    var isCameraAvailable = UIImagePickerController.isSourceTypeAvailable(.camera)

    /// The text and the send state. A caller gives a model only to start with
    /// one that has content: the DEBUG fixture and the tests.
    @State var model = ComposerModel()
    /// Raised when an edit starts, so the keyboard comes up on the original
    /// text (MATRIX-252), as the Mac composer takes the focus.
    @State private var editFocusRequests = 0
    /// MATRIX-285: the attach menu's pickers.
    @State private var isPhotoPickerShown = false
    @State private var isFileImporterShown = false
    @State private var isCameraShown = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ComposerGlassChrome(usesGlass: !reduceTransparency) {
            if model.canAttach {
                attachButton
            }
        } field: {
            fieldRows
        }
        .task(id: ComposerContentKey(text: model.text, attachmentCount: model.attachments.attachments.count)) {
            // MATRIX-253: a loaded draft is no typing.
            if model.takeRestoredText() {
                await target.draftDidRestore(hasContent: !model.text.isEmpty || !model.attachments.isEmpty)
                return
            }
            // As the Mac composer: a notice on every non-empty change. The
            // SDK times it out, and sending clears it. A merged chat's
            // target also keeps its member while the field has text or
            // attachments.
            await target.contentDidChange(isTextEmpty: model.text.isEmpty, hasAttachments: !model.attachments.isEmpty)
        }
        .modifier(ComposerDraftHooks(model: model, target: target, scenePhase: scenePhase))
        // MATRIX-285: the attach menu's two pickers.
        .photosPicker(
            isPresented: $isPhotoPickerShown,
            selection: $photoSelection,
            selectionBehavior: .ordered,
            matching: .any(of: [.images, .videos]),
            preferredItemEncoding: .current
        )
        .onChange(of: photoSelection) {
            let items = photoSelection
            guard !items.isEmpty else { return }
            photoSelection = []
            Task { await model.importAttachments { await ComposerAttachmentImport.stage(items) } }
        }
        .fileImporter(isPresented: $isFileImporterShown, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            switch result {
            case let .success(urls):
                Task { await model.importAttachments { ComposerAttachmentImport.stage(pickedFiles: urls) } }
            case let .failure(error):
                Logger.composerIOS.error("file picker failed: \(error)")
            }
        }
        // MATRIX-251: the camera, full screen as in Messages.
        .fullScreenCover(isPresented: $isCameraShown) {
            ComposerCameraPicker { capture in
                isCameraShown = false
                guard let capture else { return }
                Task { await model.importAttachments { await ComposerAttachmentImport.stage(capture) } }
            }
            .ignoresSafeArea()
        }
        // MATRIX-285: iPad drag and drop of images and files. A text drag
        // onto the field drops as text there.
        .onDrop(of: [.item], isTargeted: nil) { providers in
            guard model.canAttach else { return false }
            let plan = ComposerItemPlan(typeIdentifiers: providers.map(\.registeredTypeIdentifiers))
            guard plan.decision != .text else { return false }
            importItems(providers, plan: plan)
            return true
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
    /// What the field holds, from the top: the merged chat's target, the edit
    /// or reply bar, the attachments, and the text with the send button.
    private var fieldRows: some View {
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
            if model.canAttach, !model.attachments.isEmpty {
                // MATRIX-285: the Mac chips, with a remove button each.
                UI.ComposerAttachmentStrip(attachments: model.attachments.attachments) {
                    model.attachments.remove($0)
                }
                .accessibilityIdentifier("composerAttachments")
            }
            HStack(alignment: .bottom, spacing: 0) {
                ComposerTextView(
                    text: $model.text,
                    placeholder: placeholder,
                    // Six lines of the largest text cover the whole timeline.
                    maxLines: dynamicTypeSize.isAccessibilitySize ? 3 : 6,
                    focusRequest: focusRequest + editFocusRequests,
                    // Edit mode pastes text only, as on the Mac.
                    onPasteItems: model.canAttach ? { providers, plan in importItems(providers, plan: plan) } : nil
                )
                .overlay(alignment: .topLeading) {
                    if model.text.isEmpty {
                        Text(placeholder)
                            // The color, not `.secondary`: on glass that
                            // style mixes with what is behind it, and its
                            // contrast falls under 3:1.
                            .foregroundStyle(Color(.secondaryLabel))
                            .lineLimit(1)
                            .padding(.vertical, ComposerGlassMetrics.textInset)
                            .allowsHitTesting(false)
                            // The text view has the same label.
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, ComposerGlassMetrics.contentInset)
                ComposerSendButton(isEditing: model.edit != nil, canSend: model.canSend) {
                    Task { await model.send(to: target) }
                }
            }
        }
        // A row that scrolls sideways stops at the field's round corners.
        .clipShape(.rect(cornerRadius: ComposerGlassMetrics.cornerRadius, style: .continuous))
    }

    /// The attach button (MATRIX-285): a menu with the camera (MATRIX-251),
    /// the photo library, and the files.
    private var attachButton: some View {
        Menu {
            ForEach(ComposerAttachSource.menuItems(cameraAvailable: isCameraAvailable), id: \.self) { source in
                Button(source.title, systemImage: source.systemImage) {
                    open(source)
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: ComposerGlassMetrics.controlSize, height: ComposerGlassMetrics.controlSize)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Attach")
        .accessibilityIdentifier("composerAttach")
    }

    /// Shows the picker of an attach menu item.
    private func open(_ source: ComposerAttachSource) {
        switch source {
        case .camera: isCameraShown = true
        case .photoLibrary: isPhotoPickerShown = true
        case .files: isFileImporterShown = true
        }
    }

    /// Attaches the items of a paste or a drop that the paste rule takes.
    private func importItems(_ providers: [NSItemProvider], plan: ComposerItemPlan) {
        Task { await model.importAttachments { await ComposerAttachmentImport.stage(providers, plan: plan) } }
    }

    private func choose(_ choice: MusicLinkSendChoice, for offer: OutboundMusicLinks) {
        Task { await model.chooseMusicLinkSend(choice, for: offer, to: target) }
    }
}

/// What the content hook of the composer watches: the text and the number
/// of attachments (MATRIX-285).
private struct ComposerContentKey: Hashable {
    let text: String
    let attachmentCount: Int
}

/// The draft's load and saves (MATRIX-253).
private struct ComposerDraftHooks: ViewModifier {
    let model: ComposerModel
    let target: ComposerTarget
    let scenePhase: ScenePhase

    func body(content: Content) -> some View {
        content
            .task {
                await model.loadDraft(from: target)
            }
            // A saved reply or edit needs the SDK timeline to find its event.
            .task(id: target.canRestoreDraftEvents) {
                await model.restoreDraftEvent(on: target)
            }
            // After a pause in typing, so a killed app keeps the draft. A
            // change of the reply or the edit saves too.
            .task(id: ComposerDraftKey(
                text: model.text,
                replyId: target.reply?.id,
                editId: model.edit?.request.id,
                isLoaded: model.isDraftLoaded
            )) {
                await model.saveDraftAfterPause(to: target)
            }
            .onChange(of: scenePhase) {
                guard ComposerModel.savesDraft(entering: scenePhase) else { return }
                // iOS lets the save end before it suspends the app.
                let backgroundTask = AppBackgroundTask(name: "Save draft") {
                    Logger.composerIOS.error("draft save: the background time ended first")
                }
                saveNow { backgroundTask.end() }
            }
            .onDisappear {
                saveNow()
            }
    }

    /// A save that the view's end does not cancel.
    ///
    /// - Parameter done: called when the save ends.
    private func saveNow(done: @escaping @MainActor () -> Void = {}) {
        Task { [model, target] in
            await model.saveDraft(to: target)
            done()
        }
    }
}

/// What the draft's pause save watches (MATRIX-253).
private struct ComposerDraftKey: Hashable {
    let text: String
    let replyId: String?
    let editId: String?
    let isLoaded: Bool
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
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        // As the placeholder: 3:1 or more on glass.
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button(action: cancel) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 24, minHeight: 24)
                    // A target of 44 pt that takes 24 pt of the bar.
                    .padding(10)
                    .contentShape(.rect)
                    .padding(-10)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(cancelLabel)
        }
        // With the largest text sizes the bar would push the field off the
        // screen. The field itself has no limit (MATRIX-301).
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        // The field cuts what is outside its rows, the target too.
        .frame(minHeight: ComposerGlassMetrics.controlSize)
    }
}
