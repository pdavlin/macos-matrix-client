import Core
import MatrixRustSDK
import Models
import OSLog
import SwiftUI
import UI

/// The body of an SDK message on iOS: formatted text, media, or a one-line
/// label for kinds outside the M1 read path.
struct TimelineMessageBody: View {
    let kind: MatrixRustSDK.MsgLikeKind
    /// The body of the row's height fingerprint: it holds the jumbo emoji
    /// decision (MATRIX-254).
    let bodyGeometry: MessageBodyGeometry
    let context: TimelineRowContext
    /// MATRIX-285: the row's event, for the upload badge of an own media
    /// local echo. Nil draws no badge.
    var event: MatrixRustSDK.EventTimelineItem?

    /// The upload of an own media local echo, or nil. The shared badge draws
    /// it over the media, as on the Mac (MATRIX-107).
    private var uploadState: MediaUploadState? {
        guard let event, event.isOwn else { return nil }
        return event.mediaUploadState
    }

    /// Cancels the upload of this local echo, as the Mac row does
    /// (MATRIX-107). The send queue removes the echo when the abort lands.
    private func cancelUpload() {
        guard let event else { return }
        guard let timeline = context.timeline else {
            Logger.timelineIOS.error("cancelUpload: no timeline for \(event.eventOrTransactionId.id, privacy: .public)")
            return
        }
        Task {
            let cancelled = await timeline.cancelMediaSend(localEcho: event)
            Logger.timelineIOS.info("cancel of media send \(event.eventOrTransactionId.id, privacy: .public) returned \(cancelled)")
        }
    }

    var body: some View {
        switch kind {
        case let .message(content: content):
            VStack(alignment: .leading, spacing: 2) {
                messageType(content.msgType)
                if content.isEdited {
                    UI.EditedMarker()
                }
            }
        case let .sticker(body, _, _):
            label("Sticker", body)
        case let .poll(question, _, _, _, _, _, _):
            label("Poll", question)
        case .redacted:
            Text("Message redacted")
                .italic()
                .foregroundStyle(.secondary)
        case let .unableToDecrypt(msg: encrypted):
            UI.UnableToDecryptView(cause: Models.UnableToDecryptCause(encrypted: encrypted))
        case let .other(eventType):
            label("Custom event", eventType.description)
        case let .liveLocation(content):
            label("Live location", content.description ?? "no description")
        }
    }

    @ViewBuilder
    private func messageType(_ type: MatrixRustSDK.MessageType) -> some View {
        switch type {
        case let .text(content):
            TimelineFormattedText(
                text: content.body,
                html: content.formatted?.format == .html ? content.formatted?.body : nil,
                bodyGeometry: bodyGeometry,
                imageLoader: context.imageLoader
            )
        case let .notice(content):
            wrapped(content.body)
                .foregroundStyle(.secondary)
        case let .emote(content):
            wrapped("* \(content.body)")
        case .image, .video, .audio, .file:
            if let media = TimelineMedia(type) {
                // An overlay, so a progress tick changes no row height.
                TimelineMediaView(media: media, context: context)
                    .mediaUploadOverlay(
                        uploadState,
                        placement: media.kind.isVisual ? .mediaCorner : .rowTrailing,
                        cancel: cancelUpload
                    )
            }
        case let .gallery(content):
            label("Gallery", content.body)
                .mediaUploadOverlay(uploadState, placement: .rowTrailing, cancel: cancelUpload)
        case let .location(content):
            label("Location", content.body)
        case let .other(msgtype, body):
            label(msgtype, body)
        }
    }

    private func wrapped(_ text: String) -> some View {
        Text(text.formatAsMarkdown)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func label(_ title: String, _ detail: String) -> some View {
        Text("\(title): \(detail)")
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }
}
