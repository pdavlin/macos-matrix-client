@testable import Core
import Foundation
import MatrixRustSDK
import Network
import os
import Testing

/// MATRIX-304: a restore builds its client with no request, so a saved
/// session opens with no network. A sign-in asks the server. The builders
/// have no store, so these tests write nothing.
@MainActor
struct HomeserverChoiceTests {
    /// A server on this Mac that counts the connections and closes each one
    /// with no answer.
    private final class CountingServer: Sendable {
        private let listener: NWListener
        private let connections = OSAllocatedUnfairLock(initialState: 0)

        init() async throws {
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { [connections] connection in
                connections.withLock { $0 += 1 }
                connection.cancel()
            }
            await withCheckedContinuation { continuation in
                listener.stateUpdateHandler = { [listener] state in
                    guard case .ready = state else { return }
                    listener.stateUpdateHandler = nil
                    continuation.resume()
                }
                listener.start(queue: .global())
            }
        }

        var url: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }
        var count: Int { connections.withLock { $0 } }

        func stop() {
            listener.cancel()
        }
    }

    @Test func aRestoreMakesNoRequest() async throws {
        let server = try await CountingServer()
        defer { server.stop() }

        let client = try await MatrixClient.builder(for: .known(url: server.url)).build()

        #expect(client.homeserver() == server.url + "/")
        #expect(client.slidingSyncVersion() == .native)
        #expect(server.count == 0)
    }

    @Test func aSignInAsksTheServer() async throws {
        let server = try await CountingServer()
        defer { server.stop() }

        await #expect(throws: ClientBuildError.self) {
            try await MatrixClient.builder(for: .discovered(serverNameOrURL: server.url)).build()
        }

        #expect(server.count > 0)
    }
}
