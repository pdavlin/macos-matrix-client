import Core
import Testing

/// MATRIX-276: Sygnal sends each pusher app id to one APNs environment.
struct PushGatewayAppIDTests {
    /// A build that Xcode installs has a sandbox token.
    @Test func debugUsesTheDevAppID() {
        #expect(PushGateway.pusherAppID(for: .debug) == "io.davlin.matrixclient.ios.dev")
    }

    /// A TestFlight build has a production token.
    @Test func releaseUsesTheBundleIdentifier() {
        #expect(PushGateway.pusherAppID(for: .release) == "io.davlin.matrixclient.ios")
    }

    /// Both app ids send to the topic of the one iOS bundle.
    @Test func apnsTopicIsTheBundleIdentifier() {
        #expect(PushGateway.apnsTopic == "io.davlin.matrixclient.ios")
    }
}
