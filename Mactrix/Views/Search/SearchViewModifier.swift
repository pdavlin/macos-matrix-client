import Core
import MatrixRustSDK
import OSLog
import SwiftUI

struct SearchViewModifier: ViewModifier {
    @Environment(AppState.self) var appState
    @Environment(WindowState.self) var windowState

    func body(content: Content) -> some View {
        @Bindable var windowState = windowState
        content
            .searchable(text: $windowState.searchQuery, tokens: $windowState.searchTokens, isPresented: windowState.searchFocused, placement: .automatic, prompt: "Search") { token in
                switch token {
                case .users:
                    Text("Users")
                case .rooms:
                    Text("Public Rooms")
                case .spaces:
                    Text("Public Spaces")
                case .messages:
                    Text("Messages")
                case let .resolvedRoomAlias(alias: alias, resolvedRoom: _):
                    Text(alias)
                case let .resolvedRoomId(roomPreview: preview):
                    Text(preview.info().roomId)
                case let .resolvedUser(profile: userProfile):
                    Text(userProfile.userId)
                }
            }
            .searchSuggestions {
                searchSuggestions
            }
            .task(id: windowState.searchQuery) {
                await calculateDirectSearchResults()
            }
    }

    @ViewBuilder
    var searchSuggestions: some View {
        switch windowState.searchDirectResult {
        case .lookingForRoom:
            HStack {
                ProgressView()
                    .scaleEffect(0.5)
                Text("Searching for room")
                    .foregroundStyle(.secondary)
            }
            Divider()
        case .lookingForUser:
            HStack {
                ProgressView()
                    .scaleEffect(0.5)
                Text("Searching for user")
                    .foregroundStyle(.secondary)
            }
            Divider()
        case .roomNotFound:
            Label("Room not found", systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
            Divider()
        case .userNotFound:
            Label("User not found", systemImage: "exclamationmark.circle")
                .foregroundStyle(.secondary)
            Divider()
        case let .resolvedRoomAlias(alias: alias, resolvedRoom: resolvedRoom):
            HStack(alignment: .firstTextBaseline) {
                Text("room")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
                Text(alias)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .searchCompletion(SearchToken.resolvedRoomAlias(alias: alias, resolvedRoom: resolvedRoom))
            Divider()
        case let .resolvedRoomId(roomPreview: roomPreview):
            HStack(alignment: .firstTextBaseline) {
                Text("room")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
                Text(roomPreview.info().roomId)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .searchCompletion(SearchToken.resolvedRoomId(roomPreview: roomPreview))
            Divider()
        case let .resolvedUser(profile: userProfile):
            HStack(alignment: .firstTextBaseline) {
                Text("user")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
                Text(userProfile.userId)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .searchCompletion(SearchToken.resolvedUser(profile: userProfile))
            Divider()
        case nil:
            EmptyView()
        }

        if windowState.searchTokens.isEmpty {
            Label("Users", systemImage: "person").searchCompletion(SearchToken.users)
            Label("Public Rooms", systemImage: "number").searchCompletion(SearchToken.rooms)
            Label("Public Spaces", systemImage: "network").searchCompletion(SearchToken.spaces)
            Label("Messages", systemImage: "magnifyingglass.circle").searchCompletion(SearchToken.messages)
        }
    }

    /// MATRIX-309: the session can end during the wait, so the client is
    /// read after it (`MatrixClient.resolveDirectSearch`).
    func calculateDirectSearchResults() async {
        let query = MatrixClient.directSearchQuery(windowState.searchQuery)
        do {
            try await Task.sleep(for: .milliseconds(300))
        } catch {
            return
        }
        guard let matrixClient = appState.matrixClient else { return }
        await matrixClient.resolveDirectSearch(query, in: windowState)
    }
}
