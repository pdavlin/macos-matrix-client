@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import Models
import XCTest

/// MATRIX-253: the SDK calls of the live composer target over the fake room,
/// the merged target's draft in memory, and the chat list's drafts.
@MainActor
final class ComposerDraftTargetTests: XCTestCase {
    private func content(_ text: String, _ kind: ComposerDraftKind = .newMessage, before: String? = nil) -> ComposerDraftContent {
        ComposerDraftContent(text: text, kind: kind, textBeforeEdit: before)
    }

    // MARK: - Chat list

    /// The row of a chat with a draft says "Draft:", in the Inbox and on
    /// the Drafts list, which keeps only those chats (MATRIX-224 on the Mac).
    func testTheChatListShowsTheDraftsAndTheDraftsFilterKeepsThem() {
        let rooms = SampleRoomListItem.sethMembers + SampleRoomListItem.all
        let drafts = ChatListDrafts(rooms: ["!dm1": "See you at 6"], merges: ["merged-seth": "Tickets?"])

        let inbox = SampleRoomListItem.chats(rooms, drafts: drafts)
        let draftsList = SampleRoomListItem.chats(rooms, filter: .drafts, drafts: drafts)

        let lines = Set(draftsList.map(\.model.previewLine.spokenText))
        XCTAssertEqual(lines, ["Draft: See you at 6", "Draft: Tickets?"])
        XCTAssertEqual(inbox.filter { $0.model.draft != nil }.count, 2)
        XCTAssertGreaterThan(inbox.count, draftsList.count)
    }

    // MARK: - Live target

    private let log = FakeSDKLog()

    private func liveTarget(
        thread: String? = nil,
        drafts: ChatListDraftsModel = ChatListDraftsModel()
    ) -> LiveComposerTarget {
        let room = LiveRoom(matrixRoom: FakeSDKRoom("!a", log))
        let timeline = if let thread {
            LiveTimeline(room: room, focusThread: thread)
        } else {
            LiveTimeline(room: room)
        }
        return LiveComposerTarget(timeline: timeline, drafts: drafts)
    }

    func testTheLiveTargetSavesAndClearsTheRoomDraftAndTellsTheChatList() async {
        let drafts = ChatListDraftsModel()
        let target = liveTarget(drafts: drafts)

        let saved = await target.saveDraft(content("See you"))
        XCTAssertTrue(saved)
        XCTAssertEqual(drafts.drafts.rooms, ["!a": "See you"])
        let cleared = await target.saveDraft(content(""))
        XCTAssertTrue(cleared)

        XCTAssertEqual(log.draftWrites, ["save !a - new See you", "clear !a -"])
        XCTAssertTrue(drafts.drafts.rooms.isEmpty)
    }

    func testTheLiveTargetSavesAReplyAsAReply() async {
        let target = liveTarget()

        _ = await target.saveDraft(content("Yes", .reply(id: "$question")))

        XCTAssertEqual(log.draftWrites, ["save !a - reply($question) Yes"])
    }

    /// A thread's draft has its root, and it does not show on the row.
    func testTheThreadTargetUsesItsRootAndLeavesTheChatList() async {
        let drafts = ChatListDraftsModel()
        let target = liveTarget(thread: "$root", drafts: drafts)

        _ = await target.saveDraft(content("In thread"))
        _ = await target.saveDraft(content(""))

        XCTAssertEqual(log.draftWrites, ["save !a $root new In thread", "clear !a $root"])
        XCTAssertTrue(drafts.drafts.rooms.isEmpty)
    }

    /// The edit of a local echo, or of no known message, is not saved.
    func testTheLiveTargetSavesNoEditItDoesNotHold() async {
        let target = liveTarget()

        let saved = await target.saveDraft(content("Fixed", .edit(id: "$unknown")))

        XCTAssertFalse(saved)
        XCTAssertTrue(log.draftWrites.isEmpty)
    }

    /// An edit saves with its event ID. A local echo has none, so its edit
    /// is not saved, and neither is an edit of another message.
    func testAnEditDraftNeedsTheEventIdOfTheEditedMessage() {
        let kind = ComposerDraftKind.edit(id: "$mine")

        XCTAssertEqual(
            LiveComposerTarget.sdkDraftType(kind, edit: ("$mine", .eventId(eventId: "$mine"))),
            .edit(eventId: "$mine")
        )
        XCTAssertNil(LiveComposerTarget.sdkDraftType(kind, edit: ("$mine", .transactionId(transactionId: "$mine"))))
        XCTAssertNil(LiveComposerTarget.sdkDraftType(kind, edit: ("$other", .eventId(eventId: "$other"))))
        XCTAssertNil(LiveComposerTarget.sdkDraftType(kind, edit: nil))
        XCTAssertEqual(LiveComposerTarget.sdkDraftType(.newMessage, edit: nil), .newMessage)
        XCTAssertEqual(LiveComposerTarget.sdkDraftType(.reply(id: "$q"), edit: nil), .reply(eventId: "$q"))
    }

    func testTheLiveTargetReadsTheDraftOfItsThread() async {
        log.drafts["!a"] = [
            "": ComposerDraft(plainText: "Room", htmlText: nil, draftType: .reply(eventId: "$q"), attachments: []),
            "$root": ComposerDraft(plainText: "Thread", htmlText: nil, draftType: .newMessage, attachments: []),
        ]

        let room = await liveTarget().loadDraft()
        let thread = await liveTarget(thread: "$root").loadDraft()
        let none = await liveTarget(thread: "$other").loadDraft()

        XCTAssertEqual(room, .draft(text: "Room", kind: .reply(id: "$q")))
        XCTAssertEqual(thread, .draft(text: "Thread", kind: .newMessage))
        XCTAssertEqual(none, .empty)
    }

    /// The whole path: the model loads from the store before it saves, and
    /// a cleared field clears the store.
    func testTheModelOverTheLiveTargetLoadsBeforeItSaves() async {
        log.drafts["!a"] = ["": ComposerDraft(plainText: "Kept", htmlText: nil, draftType: .newMessage, attachments: [])]
        let target = liveTarget()
        let model = ComposerModel()

        await model.saveDraft(to: target)
        await model.loadDraft(from: target)
        XCTAssertEqual(model.text, "Kept")
        XCTAssertTrue(log.draftWrites.isEmpty)

        model.text = ""
        await model.saveDraft(to: target)
        XCTAssertEqual(log.draftWrites, ["clear !a -"])
    }

    // MARK: - Merged target

    /// The merged chat keeps its draft in memory and shows it on its row. No
    /// member room's SDK draft is read or written.
    func testTheMergedTargetKeepsTheDraftInMemory() async throws {
        let client = try await FakeSDKClient.makeClient([FakeSDKRoom("!s1", log), FakeSDKRoom("!s2", log)], log: log)
        let merge = MergedChat(id: "m-\(UUID())", name: "Seth", rooms: ["!s1", "!s2"])
        let session = MergedComposerSession(timeline: MergedLiveTimeline(client: client, merge: merge), merge: merge, client: client)
        let target = MergedComposerTarget(session: session, client: client)

        let empty = await target.loadDraft()
        XCTAssertEqual(empty, .empty)
        _ = await target.saveDraft(content("Hey"))
        XCTAssertEqual(session.draftText, "Hey")
        XCTAssertEqual(client.composerDrafts.drafts.merges[merge.id], "Hey")
        let loaded = await target.loadDraft()
        XCTAssertEqual(loaded, .draft(text: "Hey", kind: .newMessage))

        // An edit keeps the text from before it.
        _ = await target.saveDraft(content("Fixed", .edit(id: "$m"), before: "Hey there"))
        XCTAssertEqual(session.draftText, "Hey there")
        _ = await target.saveDraft(content(""))
        XCTAssertEqual(session.draftText, "")
        XCTAssertNil(client.composerDrafts.drafts.merges[merge.id])

        XCTAssertTrue(log.draftWrites.isEmpty)
    }
}
