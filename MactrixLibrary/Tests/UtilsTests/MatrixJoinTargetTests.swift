import Testing
import Utils

/// MATRIX-75: the bare room addresses the New Chat join field accepts.
/// The `matrix:` URIs and matrix.to links go through the SDK
/// (`MatrixJoinAddressTests` in CoreTests, MATRIX-269).
struct MatrixJoinTargetTests {
    private func parse(_ input: String) -> MatrixJoinTarget? {
        MatrixJoinTarget(parsing: input)
    }

    @Test func roomAlias() {
        #expect(parse(" #general:example.org ") == MatrixJoinTarget(roomIdOrAlias: "#general:example.org", viaServers: []))
    }

    @Test func roomIdRoutesThroughItsOwnServerByDefault() {
        #expect(parse("!abc:example.org") == MatrixJoinTarget(roomIdOrAlias: "!abc:example.org", viaServers: ["example.org"]))
    }

    @Test func roomIdWithViaServers() {
        #expect(
            parse("!abc:example.org?via=a.org&via=b.org")
                == MatrixJoinTarget(roomIdOrAlias: "!abc:example.org", viaServers: ["a.org", "b.org"])
        )
    }

    @Test func serverlessRoomIdHasNoDefaultVia() {
        #expect(parse("!opaqueV12Id") == MatrixJoinTarget(roomIdOrAlias: "!opaqueV12Id", viaServers: []))
    }

    @Test func rejectsOtherInput() {
        #expect(parse("") == nil)
        #expect(parse("general") == nil)
        #expect(parse("#general") == nil)
        #expect(parse("#:example.org") == nil)
        #expect(parse("!") == nil)
        #expect(parse("https://example.org/#/#general:example.org") == nil)
        #expect(parse("matrix:r/general:example.org") == nil)
    }
}
