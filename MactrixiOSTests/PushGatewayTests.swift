import Core
@testable import MactrixiOS
import XCTest

/// MATRIX-89: the pusher values that the Sygnal deployment (MATRIX-90) must match.
final class PushGatewayTests: XCTestCase {
    func testGatewayURL() {
        XCTAssertEqual(PushGateway.url, "https://davlin-matrix.exe.xyz/_matrix/push/v1/notify")
    }

    func testAPNsTopicIsTheAppBundleIdentifier() {
        XCTAssertEqual(PushGateway.apnsTopic, "io.davlin.matrixclient.ios")
        XCTAssertEqual(PushGateway.apnsTopic, Bundle.main.bundleIdentifier)
    }

    /// MATRIX-276: the tests run in Debug, so the app registers the sandbox app id.
    @MainActor
    func testDebugBuildRegistersTheDevAppID() {
        XCTAssertEqual(PushRegistration.buildKind, .debug)
        XCTAssertEqual(PushGateway.pusherAppID(for: PushRegistration.buildKind), "io.davlin.matrixclient.ios.dev")
    }

    func testDefaultPayloadRunsTheExtension() {
        XCTAssertEqual(
            PushGateway.defaultPayload,
            #"{"aps":{"alert":{"body":"New message","title":"Round"},"mutable-content":1}}"#
        )
    }

    @MainActor
    func testLanguageIsNotEmpty() {
        XCTAssertFalse(PushRegistration.language.isEmpty)
    }
}
