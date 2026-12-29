import Core
import MatrixRustSDK
import Models
import OSLog
import SwiftUI
import UI

struct SearchRoomInspectorView: View {
    @Environment(AppState.self) var appState
    @Environment(WindowState.self) var windowState

    @State var searching: Bool = false
    @State var roomListSelection: String?

    @State var roomSearch: LiveRoomSearch?

    var body: some View {
        List(selection: $roomListSelection) {
            Section("Room search results") {
                if searching {
                    Group {
                        Text("First room")
                        Text("Second room")
                        Text("Third room")
                    }.redacted(reason: .placeholder)
                } else {
                    ForEach(roomSearch?.rooms ?? [], id: \.roomId) { room in
                        VStack(alignment: .leading) {
                            Text(room.name ?? "unknown name")
                                .help(room.name ?? "unknown name")
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(room.roomId)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .help(room.roomId)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
        }
        .onChange(of: roomListSelection) { _, selectedRoom in
            guard let selectedRoom else { return }
            // MATRIX-330.
            if let index = roomSearch?.rooms.firstIndex(where: { $0.roomId == selectedRoom }) {
                AnalyticsRecorder.note(.searchOpenResult(index: index))
            }
            windowState.noteOpenSource(.search, for: .room(selectedRoom))
            windowState.selectedRoomId = selectedRoom
        }
        .task(id: windowState.searchQuery) {
            do {
                guard let matrixClient = appState.matrixClient else { return }

                let roomSearch: LiveRoomSearch
                if let rs = self.roomSearch {
                    roomSearch = rs
                } else {
                    roomSearch = try await LiveRoomSearch(roomDirectorySearch: matrixClient.liveClient().roomDirectorySearch())
                    self.roomSearch = roomSearch
                }

                guard !windowState.searchQuery.isEmpty else {
                    roomSearch.rooms.removeAll()
                    return
                }

                searching = true
                defer { searching = false }

                try await Task.sleep(for: .milliseconds(500))

                let started = ContinuousClock.now
                try await roomSearch.search(query: windowState.searchQuery)
                // MATRIX-330: the query's length only, never its text.
                AnalyticsRecorder.note(.searchRun(
                    surface: .roomSearch,
                    queryLength: windowState.searchQuery.count,
                    results: roomSearch.rooms.count,
                    ms: (ContinuousClock.now - started).milliseconds
                ))
            } catch is CancellationError {
                /* search cancelled */
            } catch {
                Logger.viewCycle.error("room search failed: \(error)")
            }
        }
    }
}
