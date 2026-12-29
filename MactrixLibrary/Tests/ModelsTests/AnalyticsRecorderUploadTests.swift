import Foundation
@testable import Models
import Testing

/// MATRIX-330: the recorder with a fake transport: the switch during an
/// upload, the user of each event, the sign-out, and the Mac's upload at a
/// deactivation. Nothing leaves the process.
extension AnalyticsStoreTests {
    /// An upload that runs when the switch goes off makes no file again:
    /// its `markUploaded` after the POST finds the queue off.
    @Test func anUploadDuringTheSwitchOffMakesNoFile() async throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let defaults = try isolatedDefaults("offDuringUpload")
        let transport = AnalyticsUploaderTests.FakeTransport(statuses: [200], delay: .milliseconds(200))
        let recorder = recorder(file: url, defaults: defaults, transport: transport)
        recorder.record(.searchOpenResult(index: 0))
        recorder.flushAndWait()
        let connection = AnalyticsUploaderTests.FakeTokens().connection(userID: Self.user)
        let upload = recorder.connect(connection)
        for _ in 0 ..< 100 where transport.requests.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(transport.requests.count == 1)
        defaults.set(false, forKey: UsageDataPreferences.storageKey)
        recorder.waitForStore()
        #expect(!fileExists(url))
        await upload.value
        recorder.waitForStore()
        #expect(!fileExists(url))
        #expect(await recorder.upload() == .notConnected)
        #expect(transport.requests.count == 1)
    }

    /// The events before the first connect go to the user that connects,
    /// and the connect uploads them.
    @Test func theConnectClaimsAndUploadsTheEarlierEvents() async throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let transport = AnalyticsUploaderTests.FakeTransport(statuses: [])
        let recorder = try recorder(file: url, defaults: isolatedDefaults("claim"), transport: transport)
        recorder.record(.searchOpenResult(index: 0))
        recorder.record(.searchOpenResult(index: 1))
        await recorder.connect(AnalyticsUploaderTests.FakeTokens().connection(userID: Self.user)).value
        #expect(transport.batches.map(\.ids.count) == [2])
        #expect(recorder.withStore { try $0.users().values.compactMap(\.self) } == [Self.user, Self.user])
    }

    /// A sign-out ends uploads. The events of one user never go with the
    /// token of another: they wait for their own user.
    @Test func eventsGoOnlyWithTheirOwnUser() async throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let transport = AnalyticsUploaderTests.FakeTransport(statuses: [])
        let recorder = try recorder(file: url, defaults: isolatedDefaults("users"), transport: transport)
        let tokens = AnalyticsUploaderTests.FakeTokens()
        let prod = tokens.connection(userID: "@patrick:davlin.io", deviceID: "PROD")
        await recorder.connect(prod).value
        recorder.record(.searchOpenResult(index: 0))
        // Another connection's disconnect does nothing.
        await recorder.disconnect(UUID()).value
        await recorder.disconnect(prod.id).value
        #expect(await recorder.upload() == .notConnected)
        #expect(transport.requests.isEmpty)

        await recorder.connect(tokens.connection(userID: "@dev:davlin.io", deviceID: "DEV")).value
        #expect(transport.requests.isEmpty)
        await recorder.connect(tokens.connection(userID: "@patrick:davlin.io", deviceID: "PROD2")).value
        #expect(transport.batches.map(\.deviceID) == ["PROD2"])
    }

    /// The Mac uploads at a deactivation only if the last 200 is older than
    /// the upload interval.
    @Test func uploadIfDueWaitsForTheInterval() async throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let transport = AnalyticsUploaderTests.FakeTransport(statuses: [])
        let recorder = try recorder(file: url, defaults: isolatedDefaults("due"), transport: transport)
        await recorder.connect(AnalyticsUploaderTests.FakeTokens().connection(userID: Self.user)).value
        recorder.record(.searchOpenResult(index: 0))
        #expect(await recorder.uploadIfDue() == .uploaded(1))
        recorder.record(.searchOpenResult(index: 1))
        #expect(await recorder.uploadIfDue() == nil)
        #expect(transport.requests.count == 1)
    }
}
