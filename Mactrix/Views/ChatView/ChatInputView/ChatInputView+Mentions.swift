import Core
import MatrixRustSDK
import Models
import SwiftUI

// MARK: - Mentions (MATRIX-105)

extension ChatInputView {
    /// Gives the mention controller this room's members and the own user id.
    /// The provider reads `LiveRoom.members` on each query, so it sees member
    /// updates without a new SDK call.
    func configureMentions() {
        let liveRoom = timeline.room
        mentions.candidateProvider = { [weak liveRoom] in
            guard let liveRoom else { return [] }
            return liveRoom.members.map {
                MentionCandidate(userId: $0.userId, displayName: $0.displayName, avatarUrl: $0.avatarUrl)
            }
        }
        if let ownUserId = try? appState.matrixClient?.client.userId() {
            mentions.excludedUserIds = [ownUserId]
        }
        // MATRIX-156: the custom emoji of the room the message goes to. In a
        // merged chat `timeline` is the target, and this runs again when the
        // target changes.
        let client = appState.matrixClient
        let roomId = timeline.room.id
        client?.loadImagePacks(forRoom: roomId)
        mentions.emojiPackProvider = { [weak client] in
            client?.imagePacks.packs(forRoom: roomId) ?? []
        }
        // MATRIX-161: each new ":" query asks again. The store reads the
        // homeserver only when its last read of the workspace is old.
        mentions.onEmojiQueryOpen = { [weak client] in
            client?.loadImagePacks(forRoom: roomId)
        }
    }

    /// Inserts the chip that the user profile "Mention" action asked for,
    /// after the draft has loaded (MATRIX-105).
    func insertPendingMention() {
        guard isDraftLoaded, let target = timeline.pendingComposerMention else { return }
        timeline.pendingComposerMention = nil
        mentions.insertMention(target)
    }
}
