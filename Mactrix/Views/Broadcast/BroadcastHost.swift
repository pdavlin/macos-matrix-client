import AppKit
import Core
import MatrixRustSDK
import Models
import SwiftUI
import UI

// MATRIX-168: the app-side glue for the broadcast (contract §11,
// 2026-11-16). The sheet's views live in `UI/Broadcast`, the rules in
// `Models` (`BroadcastTarget`, `BroadcastDraft`, `BroadcastRun`), and the
// send in `Core` (`MatrixClient.sendBroadcast(text:toRoom:)`). MATRIX-177:
// the image input (file picker, paste, drop) is in `BroadcastImageInput`.

/// What a window can broadcast to now.
@MainActor
enum SidebarBroadcast {
    /// The name of the window's rail filter, or nil when a broadcast is not
    /// available: the Inbox, a single-room window, no account, or a filter
    /// with no chat.
    ///
    /// Cheap: the sidebar and the File menu read it on each update. It does
    /// not depend on the chat-list filter (Unread, People).
    static func filterName(client: MatrixClient?, windowState: WindowState) -> String? {
        guard let client, !windowState.isSingleRoomWindow,
              let name = SidebarRail.filterName(client: client, windowState: windowState),
              SidebarRail.narrowingRoomIds(client: client, windowState: windowState)?.isEmpty == false
        else { return nil }
        return name
    }

    /// The request for the window's rail filter, or nil when a broadcast is
    /// not available or the account holds no chat of the filter.
    ///
    /// MATRIX-172: the targets are every chat of the rail filter that the
    /// account has. They come from the account's unfiltered room list (the
    /// Dock badge tracker's), so the sidebar's page and the chat-list filter
    /// (Unread, People) do not narrow them. `BroadcastTargetList.make` has
    /// the rule. They are read once, here, so the list does not change
    /// while the sheet is open.
    static func request(client: MatrixClient?, windowState: WindowState) -> BroadcastRequest? {
        guard let client, let name = filterName(client: client, windowState: windowState) else { return nil }
        // `listedRooms` (MATRIX-171) holds each room when the SDK lists it;
        // `chats` gets a room after its room info is read.
        let tracker = client.dockBadge.unreadChats
        let source = BroadcastChatSource(
            sidebarEntries: client.chatListEntries(rooms: client.chatRooms),
            accountChatIds: Set(tracker.chats.keys).union(tracker.listedRooms.map { $0.room.id() }),
            accountListLimit: Int(UnreadChatsTracker.pageSize),
            row: { client.chatListRow(forRoomId: $0) }
        )
        let list = BroadcastTargetList.make(
            source: source,
            filter: SidebarRail.filter(client: client, windowState: windowState),
            labels: client.labels?.document ?? ChatLabelDocument(),
            spaces: client.roomAccounts.spaceMap,
            document: client.mergedChats?.document ?? MergedChatDocument()
        )
        return list.targets.isEmpty ? nil : BroadcastRequest(filterName: name, targets: list.targets, gap: list.gap)
    }
}

/// The key window's broadcast, for the File menu item.
struct BroadcastCommand: Equatable {
    /// The label's or the space's name, for the item title.
    let filterName: String
    /// The window the sheet opens in.
    let windowState: WindowState
    /// Opens the sheet in the window.
    let open: @MainActor () -> Void

    /// The menu rebuilds only when the title or the window changes. `open`
    /// reads the window's state and the client when it runs, because
    /// SwiftUI keeps the old command while each new one is equal to it
    /// (MATRIX-235).
    static func == (lhs: BroadcastCommand, rhs: BroadcastCommand) -> Bool {
        lhs.filterName == rhs.filterName && lhs.windowState === rhs.windowState
    }
}

extension FocusedValues {
    /// The key window's broadcast, published by `BroadcastCommandPublisher`.
    /// Nil when the window has nothing to broadcast to.
    @Entry var broadcastCommand: BroadcastCommand?
}

/// Publishes the window's `BroadcastCommand` for the File menu.
///
/// A modifier, as `GoNavigationPublisher`, so a room list change
/// re-evaluates only this body.
struct BroadcastCommandPublisher: ViewModifier {
    @Environment(AppState.self) private var appState
    let windowState: WindowState

    func body(content: Content) -> some View {
        content.focusedSceneValue(\.broadcastCommand, command)
    }

    private var command: BroadcastCommand? {
        guard let name = SidebarBroadcast.filterName(client: appState.matrixClient, windowState: windowState) else { return nil }
        return BroadcastCommand(filterName: name, windowState: windowState) { [appState, windowState] in
            windowState.broadcast = SidebarBroadcast.request(client: appState.matrixClient, windowState: windowState)
        }
    }
}

/// The state of one broadcast sheet: the draft, the step, the run, and the
/// image input (MATRIX-177).
///
/// Nothing is stored: the draft and the run end with the sheet.
@MainActor @Observable
final class BroadcastHostModel {
    let request: BroadcastRequest
    var draft: BroadcastDraft
    var typedCount = ""
    var step: BroadcastSheetStep = .compose
    var run: BroadcastRun?
    /// Why the last image was not taken, or what was left out.
    var imageNotice: String?
    /// The sheet's window, for the paste monitor and the file picker.
    @ObservationIgnored weak var window: NSWindow?

    @ObservationIgnored private let pasteMonitor = BroadcastPasteMonitor()
    @ObservationIgnored private var measureTask: Task<Void, Never>?

    init(request: BroadcastRequest) {
        self.request = request
        self.draft = BroadcastDraft(targets: request.targets)
    }

    /// Puts a picked, pasted, or dropped image in the draft.
    ///
    /// - Returns: true if the input was used (an image, or a notice).
    @discardableResult
    func apply(_ input: BroadcastImageInput) -> Bool {
        switch input {
        case .nothing:
            return false
        case let .rejected(notice):
            imageNotice = notice
            return true
        case let .image(attachment, notice):
            setImage(attachment)
            imageNotice = notice
            return true
        }
    }

    /// Puts the image in the draft and measures it (the size and the
    /// thumbnail), as the composer does. Review waits for the measurement.
    private func setImage(_ attachment: ComposerAttachment) {
        measureTask?.cancel()
        draft.image = attachment
        measureTask = Task { [weak self] in
            // Detached: ImageIO work stays off the main actor.
            let measurement = await Task.detached(priority: .userInitiated) {
                await MediaAttachmentMeasurer.measure(attachment)
            }.value
            guard let self, !Task.isCancelled, draft.image?.id == attachment.id else { return }
            draft.image?.measurement = measurement
        }
    }

    /// Opens the file picker for one image.
    func pickImage() {
        BroadcastImageInput.presentOpenPanel(for: window) { [weak self] input in
            self?.apply(input)
        }
    }

    /// Takes a drop, if it can hold an image.
    func drop(_ providers: [NSItemProvider]) -> Bool {
        guard step == .compose, BroadcastImageInput.mayHoldImage(providers) else { return false }
        Task { [weak self] in
            let input = await BroadcastImageInput.take(providers: providers)
            self?.apply(input)
        }
        return true
    }

    /// Starts to take Command-V with an image while the compose step shows.
    func startPasteMonitor() {
        pasteMonitor.start(
            window: { [weak self] in self?.window },
            isEnabled: { [weak self] in self?.step == .compose },
            take: { [weak self] input in self?.apply(input) ?? false }
        )
    }

    /// Ends the sheet: no further send starts, and the paste monitor stops.
    func end() {
        run?.stop()
        measureTask?.cancel()
        pasteMonitor.stop()
    }

    /// Starts the run. The review step's button is the one caller, and the
    /// confirm rule is checked again here.
    ///
    /// MATRIX-177: for an image, each target's route comes from its room's
    /// encryption state now (`BroadcastImageRoute`): the unencrypted chats
    /// share one upload, and every other chat gets its own.
    func start(client: MatrixClient?) {
        let selected = draft.selectedTargets(in: request.targets)
        guard run == nil, draft.canReview(targets: request.targets),
              let message = draft.outgoingMessage,
              BroadcastConfirmation.isConfirmed(targetCount: selected.count, typedCount: typedCount),
              let client
        else { return }
        var sharedUploadTargetIds = Set<String>()
        if case .image = message {
            sharedUploadTargetIds = BroadcastImageRoute.sharedUploadTargetIds(selected) { client.broadcastEncryption(roomId: $0) }
        }
        let newRun = BroadcastRun(
            targets: selected,
            message: message,
            sharedUploadTargetIds: sharedUploadTargetIds,
            send: { [weak client] target, delivery in
                guard let client else { throw BroadcastSendError.clientUnavailable }
                try await client.sendBroadcast(delivery, toRoom: target.roomId)
            },
            upload: { [weak client] image in
                guard let client else { throw BroadcastSendError.clientUnavailable }
                return try await client.uploadBroadcastImage(image)
            },
            pause: {
                try? await Task.sleep(for: MatrixClient.broadcastPause)
            }
        )
        run = newRun
        step = .progress
        // Not tied to the view: a send in flight finishes if the sheet
        // closes. `stop()` ends the run.
        Task { await newRun.start() }
    }
}

/// The broadcast sheet of one window.
struct BroadcastHost: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @State private var model: BroadcastHostModel
    @State private var confirmsClose = false

    init(request: BroadcastRequest) {
        self._model = State(initialValue: BroadcastHostModel(request: request))
    }

    var body: some View {
        @Bindable var model = model
        BroadcastSheet(
            filterName: model.request.filterName,
            targets: model.request.targets,
            gap: model.request.gap,
            draft: $model.draft,
            typedCount: $model.typedCount,
            step: model.step,
            states: model.run?.states ?? [:],
            phase: model.run?.phase ?? .idle,
            imageLoader: appState.matrixClient,
            imageNotice: model.imageNotice,
            actions: actions
        )
        .background(BroadcastWindowReader { [model] window in model.window = window })
        .confirmationDialog("Stop the broadcast?", isPresented: $confirmsClose) {
            Button("Stop and Close", role: .destructive) {
                model.run?.stop()
                dismiss()
            }
            Button("Continue", role: .cancel) {}
        } message: {
            Text("The chats that are still waiting get no message. Sent messages are not recalled.")
        }
        .onAppear {
            model.startPasteMonitor()
        }
        // The window closed, or the account signed out: no further send
        // starts. The send in flight finishes.
        .onDisappear {
            model.end()
        }
    }

    private var actions: BroadcastSheetActions {
        BroadcastSheetActions(
            review: {
                guard model.draft.canReview(targets: model.request.targets) else { return }
                model.typedCount = ""
                model.step = .review
            },
            back: {
                model.typedCount = ""
                model.step = .compose
            },
            send: { model.start(client: appState.matrixClient) },
            stop: { model.run?.stop() },
            retryFailed: {
                guard let run = model.run else { return }
                Task { await run.retryFailed() }
            },
            close: {
                if model.run?.isActive == true {
                    confirmsClose = true
                } else {
                    dismiss()
                }
            },
            pickImage: { model.pickImage() },
            dropImage: { model.drop($0) },
            retryUpload: {
                guard let run = model.run else { return }
                Task { await run.retryUpload() }
            }
        )
    }
}
