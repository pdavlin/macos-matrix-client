@testable import Core
import MatrixRustSDK
import Testing
import Utils

/// The options of every client that `MatrixClient.clientBuilder` makes. The
/// SDK's builder cannot show them, so a fake one records the calls.
@MainActor
struct ClientOptionsTests {
    /// The missing events: MATRIX-312, MATRIX-314. The lock: MATRIX-96. The
    /// threads: MATRIX-286.
    @Test(arguments: [
        (ClientProcess.app, ClientPlatform.macOS, ["missing events true"]),
        (.app, .iOS, ["missing events false", "lock app"]),
        (.notificationServiceExtension, .iOS, ["missing events false", "lock nse"]),
    ])
    func everyClientHasTheOptions(process: ClientProcess, platform: ClientPlatform, own: [String]) {
        let builder = RecordingBuilder(noHandle: .init())
        _ = MatrixClient.clientBuilder(
            homeserver: .known(url: "http://127.0.0.1"),
            storeId: "test",
            storePassphrase: "test",
            process: process,
            platform: platform,
            base: builder
        )
        let shared = ["store", "threads true, subscriptions false", "cross-signing true", "user agent \(ClientIdentity.current.userAgent)"]
        #expect(builder.calls == shared + own)
    }

    @Test(arguments: [
        ("http://127.0.0.1:18312", "http://127.0.0.1:18312"),
        ("http://127.0.0.1:1@example.invalid", nil),
        ("http://127.0.0.1.example.invalid:1", nil),
        ("http://example.invalid:1", nil),
        ("https://127.0.0.1:1", nil),
        ("", nil),
        (nil, nil),
    ] as [(String?, String?)])
    func theLocalServerIsOnThisMac(address: String?, accepted: String?) {
        #expect(LocalServer.accepted(address) == accepted)
    }
}

private final class RecordingBuilder: ClientBuilder, @unchecked Sendable {
    private(set) var calls: [String] = []

    private func record(_ call: String) -> ClientBuilder {
        calls.append(call)
        return self
    }

    override func sqliteStore(config _: SqliteStoreBuilder) -> ClientBuilder {
        record("store")
    }

    override func threadsEnabled(enabled: Bool, threadSubscriptions: Bool) -> ClientBuilder {
        record("threads \(enabled), subscriptions \(threadSubscriptions)")
    }

    override func autoEnableCrossSigning(autoEnableCrossSigning: Bool) -> ClientBuilder {
        record("cross-signing \(autoEnableCrossSigning)")
    }

    override func userAgent(userAgent: String) -> ClientBuilder {
        record("user agent \(userAgent)")
    }

    override func enableAutomaticBackPagination(enableAutomaticBackPagination: Bool) -> ClientBuilder {
        record("missing events \(enableAutomaticBackPagination)")
    }

    override func crossProcessLockConfig(crossProcessLockConfig: CrossProcessLockConfig) -> ClientBuilder {
        guard case let .multiProcess(holderName) = crossProcessLockConfig else { return record("no lock") }
        return record("lock \(holderName)")
    }
}
