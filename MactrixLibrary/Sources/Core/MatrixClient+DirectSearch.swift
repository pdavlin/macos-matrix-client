import Foundation
import MatrixRustSDK
import OSLog

// MARK: - The direct result of the Mac search field

public extension MatrixClient {
    /// The query of the search field as the direct search reads it: a
    /// matrix.to link becomes its address, and a user ID is in lower case.
    nonisolated static func directSearchQuery(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespaces)

        let matrixToPrefix = "https://matrix.to/#/"
        if result.starts(with: matrixToPrefix) {
            result = String(result.dropFirst(matrixToPrefix.count))
            result = result.removingPercentEncoding ?? result
        }

        if result.starts(with: "@") {
            result = result.lowercased()
        }

        return result
    }

    /// Resolves a room alias, a user ID, or a room ID in `query`, and puts
    /// the result in `windowState.searchDirectResult`.
    ///
    /// MATRIX-309: the search field calls this after a wait of 300 ms, and
    /// the user can sign out in that time or during a server request. So
    /// this reads the SDK client one time, and after each request it writes
    /// nothing when the session ended.
    func resolveDirectSearch(_ query: String, in windowState: WindowState) async {
        guard let client, !sessionHasEnded else { return }

        let roomAliasRegex = /\#[^:]+\:[^\s]*/
        let userIdRegex = /\@[a-z0-9._=\-\/+]+\:[^\s]*/
        let roomIdRegex = /\![^:]+\:[^\s]*/

        if query.wholeMatch(of: roomAliasRegex) != nil {
            Logger.viewCycle.debug("Matched room alias in query: \(query)")
            windowState.searchDirectResult = .lookingForRoom(alias: query)
            let resolved: ResolvedRoomAlias?
            do {
                resolved = try await client.resolveRoomAlias(roomAlias: query)
            } catch {
                guard !sessionHasEnded else { return }
                Logger.viewCycle.error("failed to resolve search query '\(query)': \(error)")
                return
            }
            guard !sessionHasEnded else { return }
            if let resolved {
                windowState.searchDirectResult = .resolvedRoomAlias(alias: query, resolvedRoom: resolved)
            } else {
                windowState.searchDirectResult = .roomNotFound(alias: query)
            }
        } else if query.wholeMatch(of: userIdRegex) != nil {
            Logger.viewCycle.debug("Matched user id in query: \(query)")
            windowState.searchDirectResult = .lookingForUser(userId: query)
            let result: SearchDirectResult
            do {
                result = try await .resolvedUser(profile: client.getProfile(userId: query))
            } catch {
                Logger.viewCycle.error("failed to resolve user \(query): \(error)")
                result = .userNotFound(userId: query)
            }
            guard !sessionHasEnded else { return }
            windowState.searchDirectResult = result
        } else if query.wholeMatch(of: roomIdRegex) != nil {
            Logger.viewCycle.debug("Matched room id in query: \(query)")
            windowState.searchDirectResult = .lookingForRoom(alias: query)
            let result: SearchDirectResult
            do {
                result = try await .resolvedRoomId(roomPreview: client.getRoomPreviewFromRoomId(roomId: query, viaServers: ["matrix.org"]))
            } catch {
                Logger.viewCycle.error("failed to resolve room id \(query): \(error)")
                result = .roomNotFound(alias: query)
            }
            guard !sessionHasEnded else { return }
            windowState.searchDirectResult = result
        } else {
            windowState.searchDirectResult = nil
        }
    }
}
