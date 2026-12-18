import Foundation
import MatrixRustSDK
import Models
import OSLog

/// Why a broadcast send did not reach a room's send queue (MATRIX-168).
public enum BroadcastSendError: LocalizedError {
    /// The Matrix client is gone (signed out).
    case clientUnavailable
    /// The client does not know the room.
    case unknownRoom

    public var errorDescription: String? {
        switch self {
        case .clientUnavailable: "The account is signed out."
        case .unknownRoom: "The chat was not found."
        }
    }
}

// MARK: - Broadcast send (MATRIX-168)

/// The real send of a broadcast (contract §11, 2026-11-16). `Models.BroadcastRun`
/// calls it once per target, one at a time.
///
/// The send goes through SDK calls only (hard rule 1), the composer's text
/// path without a reply and without mentions:
///
/// - The room comes from the sidebar's room list, else from
///   `Client.getRoom(roomId:)`, as a forward's target does.
/// - If the text can hold a `:name:` token, the room's image packs load
///   first, and `ComposerEmojiMarkup.resolving(markdown:packs:)` resolves
///   the tokens against that room's packs, as the composer does. So the
///   same text can give a different emoji image in each workspace, and a
///   token a room does not know stays as text there.
/// - `messageEventContentFromMarkdown(md:)` builds the content, the call
///   the composer uses.
/// - `Timeline.send(msg:)` on a timeline from
///   `Room.timelineWithConfiguration(configuration:)` puts the message in
///   the room's send queue. The timeline is a local value with no listener,
///   so it is released when the call returns. No timeline stays alive after
///   the run.
///
/// The call returns when the send queue has the message. From then on the
/// queue owns it: a later failure shows on the local echo in that chat,
/// with retry and discard, as for a message from the composer.
public extension MatrixClient {
    /// The pause between two rooms of a broadcast.
    static let broadcastPause: Duration = .milliseconds(400)

    /// Puts one broadcast message into a room's send queue.
    ///
    /// - Parameters:
    ///   - text: The message, as typed. Markdown, and `:name:` tokens of the
    ///     room's image packs.
    ///   - roomId: The room the message goes to.
    /// - Throws: `BroadcastSendError`, or the SDK error.
    func sendBroadcast(text: String, toRoom roomId: String) async throws {
        try await sendText(text, toRoom: roomId, threadRoot: nil)
        Logger.matrixClient.info("broadcast: queued a message for \(roomId)")
    }

    /// Puts a typed text message into a room's send queue, by the steps
    /// above. A broadcast and a notification reply (MATRIX-221) use it.
    ///
    /// - Parameters:
    ///   - text: The message, as typed. Markdown, and `:name:` tokens of the
    ///     room's image packs.
    ///   - roomId: The room the message goes to.
    ///   - threadRoot: The root of the thread the message goes into, or nil
    ///     for the main timeline.
    ///   - waitsUntilSent: MATRIX-255: return when the send queue sent the
    ///     message, not when it has it. See
    ///     `sendText(_:to:packs:threadRoot:waitsUntilSent:)`.
    /// - Throws: `BroadcastSendError`, the SDK error, `ReplySendFailure`, or
    ///   `CancellationError`.
    func sendText(_ text: String, toRoom roomId: String, threadRoot: String?, waitsUntilSent: Bool = false) async throws {
        guard let sdkClient: ClientProtocol = client else { throw BroadcastSendError.clientUnavailable }
        let sidebarRoom: MatrixRustSDK.Room? = rooms.first(where: { $0.id == roomId })?.room
        guard let room = try sidebarRoom ?? sdkClient.getRoom(roomId: roomId) else {
            throw BroadcastSendError.unknownRoom
        }
        var packs: [ImagePack] = []
        if BroadcastText.mayHoldEmojiToken(text) {
            packs = await loadedImagePacks(forRoom: roomId)
        }
        try await Self.sendText(text, to: room, packs: packs, threadRoot: threadRoot, waitsUntilSent: waitsUntilSent)
    }

    /// Builds the content and puts it into the room's send queue.
    ///
    /// A message for a thread goes out through a timeline with the focus on
    /// that thread: the SDK adds the thread relation only there
    /// (`LiveTimeline+ReplyRoute`).
    ///
    /// - Parameters:
    ///   - text: The message, as typed.
    ///   - room: The SDK room.
    ///   - packs: The room's image packs, for the `:name:` tokens.
    ///   - threadRoot: The thread root, or nil for the main timeline.
    ///   - waitsUntilSent: MATRIX-255: false returns when the send queue has
    ///     the message. True keeps the timeline and listens to it until the
    ///     message's local echo is sent or failed (`LocalEchoSendWatch`).
    ///     On a failure, the message is aborted through its send handle, as
    ///     the Discard of `ThreadReplyWatch` does, so it cannot go out later,
    ///     and `ReplySendFailure` is thrown. If the abort finds the message
    ///     sent, the send counts as sent. A cancel of the task throws
    ///     `CancellationError`: the message then stays in the queue.
    ///
    /// MATRIX-286: a message in a thread follows the thread when the queue
    /// has it, also if the wait fails later.
    static func sendText(
        _ text: String,
        to room: MatrixRustSDK.Room,
        packs: [ImagePack],
        threadRoot: String?,
        waitsUntilSent: Bool = false
    ) async throws {
        let markdown = ComposerEmojiMarkup.resolving(markdown: text, packs: packs)
        let message: RoomMessageEventContentWithoutRelation = messageEventContentFromMarkdown(md: markdown)
        var configuration = forwardTimelineConfiguration
        if let threadRoot {
            configuration.focus = .thread(rootEventId: threadRoot)
        }
        let timeline: Timeline = try await room.timelineWithConfiguration(configuration: configuration)
        guard waitsUntilSent else {
            _ = try await timeline.send(msg: message)
            ownMessageQueued(in: room, threadRoot: threadRoot)
            return
        }
        // The listener first, so that its first update has the items from
        // before the send.
        let listener = AsyncSDKListener<[TimelineDiff]>()
        let handle = await timeline.addListener(listener: listener)
        defer {
            handle.cancel()
            withExtendedLifetime(timeline) {}
        }
        let sendHandle = try await timeline.send(msg: message)
        ownMessageQueued(in: room, threadRoot: threadRoot)

        var items: [TimelineItem] = []
        var watch = LocalEchoSendWatch(text: markdown)
        for await diffs in listener {
            for diff in diffs {
                ThreadReplyWatch.apply(diff, to: &items)
            }
            let echoes = items.compactMap { item -> LocalEchoSendWatch.Echo? in
                guard let event = item.asEvent(), let state = event.sendState else { return nil }
                return LocalEchoSendWatch.Echo(id: event.eventOrTransactionId.id, state: state, body: event.content.messageBody)
            }
            switch watch.update(echoes: echoes, isSendQueueEnabled: room.isSendQueueEnabled()) {
            case .sent:
                return
            case let .failed(reason):
                guard await abort(sendHandle) else {
                    Logger.matrixClient.info("notification reply: the abort found the message sent")
                    return
                }
                throw ReplySendFailure(message: reason)
            case nil:
                continue
            }
        }
        // The listener ends only when the task is cancelled.
        throw CancellationError()
    }

    /// MATRIX-286: a message in a thread follows the thread.
    private static func ownMessageQueued(in room: MatrixRustSDK.Room, threadRoot: String?) {
        if let threadRoot {
            ThreadFollowStore.shared.ownMessageQueued(inThread: threadRoot, room: room)
        }
    }

    /// MATRIX-255: aborts a failed message in the send queue, the call of
    /// `ThreadReplyWatch.discard(_:)`.
    ///
    /// - Returns: false when the queue had nothing to abort: the message
    ///   went out. A failed abort counts as aborted: the message is still
    ///   not sent.
    private static func abort(_ sendHandle: SendHandle) async -> Bool {
        do {
            let aborted = try await sendHandle.abort()
            Logger.matrixClient.info("notification reply: abort returned \(aborted)")
            return aborted
        } catch {
            Logger.matrixClient.error("notification reply: the abort failed: \(String(describing: error), privacy: .public)")
            return true
        }
    }
}

private extension MatrixRustSDK.TimelineItemContent {
    /// MATRIX-255: the plain body of a message, or nil for other content.
    var messageBody: String? {
        guard case let .msgLike(content: msgLike) = self, case let .message(content: message) = msgLike.kind else { return nil }
        return message.body
    }
}

/// MATRIX-255: the send queue had the message, and its send failed. The
/// message was aborted.
public struct ReplySendFailure: LocalizedError, Equatable {
    public let message: String

    public var errorDescription: String? {
        message
    }
}

// MARK: - Image broadcast (MATRIX-177)

/// The image of a broadcast (contract §11, 2026-12-01), through SDK calls
/// only (hard rule 1):
///
/// - `broadcastEncryption(roomId:)` reads `Room.encryptionState()`.
///   `BroadcastImageRoute` gives the shared upload only to a room that is
///   known to be unencrypted.
/// - `uploadBroadcastImage(_:)` uploads the image (and its thumbnail) one
///   time with `Client.uploadMedia(mimeType:data:progressWatcher:)`: a
///   plain upload that gives the `mxc://` URL.
/// - An unencrypted room gets `.uploadedImage`: an `ImageMessageContent` on
///   `MediaSource.fromUrl(url:)`, made into a message by
///   `messageEventContentNew(msgtype:)` and queued with
///   `Timeline.send(msg:)`. No second upload.
/// - Any other room gets `.ownImage`: the composer's `Timeline.sendImage`
///   (MATRIX-106), so the room's send queue uploads the image and encrypts
///   it for that room. The call returns when the join handle returns.
///
/// `formattedCaption` is nil on both routes. On the shared route the
/// caption is plain text: the SDK has no call that makes the HTML of a
/// Markdown caption for a message the app builds. On the own-upload route
/// the SDK treats the caption as it treats the composer's.
public extension MatrixClient {
    /// The encryption state of a broadcast target's room, or nil when the
    /// client does not know the room.
    func broadcastEncryption(roomId: String) -> Models.EncryptionState? {
        sdkRoom(forBroadcast: roomId)?.encryptionState().asModel
    }

    /// Uploads a broadcast image one time, for every unencrypted target.
    ///
    /// A failed thumbnail upload only costs the thumbnail: the image goes
    /// without one.
    ///
    /// - Parameter image: the image, measured.
    /// - Returns: the `mxc://` URLs.
    /// - Throws: `BroadcastSendError`, a file read error, or the SDK error.
    func uploadBroadcastImage(_ image: BroadcastImage) async throws -> BroadcastUpload {
        guard let sdkClient: ClientProtocol = client else { throw BroadcastSendError.clientUnavailable }
        let attachment = image.attachment
        let data = try await Self.bytes(of: attachment)
        let url: String = try await sdkClient.uploadMedia(
            mimeType: attachment.mimeType ?? "application/octet-stream",
            data: data,
            progressWatcher: nil
        )
        var thumbnailUrl: String?
        if let thumbnail = MediaSendInfo(attachment: attachment).thumbnail {
            do {
                thumbnailUrl = try await sdkClient.uploadMedia(
                    mimeType: thumbnail.mimeType,
                    data: thumbnail.data,
                    progressWatcher: nil
                )
            } catch {
                Logger.matrixClient.error("broadcast: the thumbnail upload failed: \(error)")
            }
        }
        Logger.matrixClient.info("broadcast: uploaded the image one time for the unencrypted chats")
        return BroadcastUpload(url: url, thumbnailUrl: thumbnailUrl)
    }

    /// Puts one broadcast message into a room's send queue: the text, the
    /// image from the shared upload, or the image with its own upload.
    ///
    /// - Parameters:
    ///   - delivery: what the room gets.
    ///   - roomId: The room the message goes to.
    /// - Throws: `BroadcastSendError`, or the SDK error.
    func sendBroadcast(_ delivery: BroadcastRun.Delivery, toRoom roomId: String) async throws {
        switch delivery {
        case let .text(text):
            try await sendBroadcast(text: text, toRoom: roomId)
            return
        case let .uploadedImage(image, upload):
            guard client != nil else { throw BroadcastSendError.clientUnavailable }
            guard let room = sdkRoom(forBroadcast: roomId) else { throw BroadcastSendError.unknownRoom }
            let timeline: Timeline = try await room.timelineWithConfiguration(configuration: Self.forwardTimelineConfiguration)
            let message = try Self.imageMessage(image, upload: upload)
            _ = try await timeline.send(msg: message)
        case let .ownImage(image):
            guard client != nil else { throw BroadcastSendError.clientUnavailable }
            guard let room = sdkRoom(forBroadcast: roomId) else { throw BroadcastSendError.unknownRoom }
            let timeline: Timeline = try await room.timelineWithConfiguration(configuration: Self.forwardTimelineConfiguration)
            let params = UploadParameters(
                source: image.attachment.uploadSource,
                caption: image.caption,
                formattedCaption: nil,
                mentions: nil,
                inReplyTo: nil
            )
            let handle = try LiveTimeline.startSingleSend(
                timeline: timeline,
                params: params,
                info: MediaSendInfo(attachment: image.attachment)
            )
            try await handle.join()
        }
        Logger.matrixClient.info("broadcast: queued an image for \(roomId)")
    }

    /// The room for a broadcast send: from the sidebar's room list, else
    /// from `Client.getRoom(roomId:)`.
    private func sdkRoom(forBroadcast roomId: String) -> MatrixRustSDK.Room? {
        if let sidebarRoom = rooms.first(where: { $0.id == roomId })?.room {
            return sidebarRoom
        }
        guard let sdkClient: ClientProtocol = client else { return nil }
        do {
            return try sdkClient.getRoom(roomId: roomId)
        } catch {
            Logger.matrixClient.error("broadcast: no room \(roomId): \(error)")
            return nil
        }
    }

    /// The image message on the shared upload.
    private static func imageMessage(
        _ image: BroadcastImage,
        upload: BroadcastUpload
    ) throws -> RoomMessageEventContentWithoutRelation {
        var info = LiveTimeline.imageInfo(MediaSendInfo(attachment: image.attachment))
        if let thumbnailUrl = upload.thumbnailUrl {
            info.thumbnailSource = try MediaSource.fromUrl(url: thumbnailUrl)
        } else {
            info.thumbnailInfo = nil
        }
        let content = try ImageMessageContent(
            filename: image.attachment.filename,
            caption: image.caption,
            formattedCaption: nil,
            source: MediaSource.fromUrl(url: upload.url),
            info: info
        )
        return try messageEventContentNew(msgtype: MatrixRustSDK.MessageType.image(content: content))
    }

    /// The bytes of an attachment. A file is read off the main actor.
    private static func bytes(of attachment: ComposerAttachment) async throws -> Data {
        switch attachment.source {
        case let .data(data):
            return data
        case let .file(url):
            return try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: url)
            }.value
        }
    }
}
