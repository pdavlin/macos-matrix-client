import Foundation

/// A room the New Chat screen's join mode can pass to
/// `Client.joinRoomByIdOrAlias(roomIdOrAlias:serverNames:)` (MATRIX-75).
///
/// This file reads the forms people type: a bare alias or room ID. A
/// `matrix:` URI or a matrix.to link goes through the SDK's parser
/// (`MatrixJoinTarget(address:)` in Core, MATRIX-269).
public struct MatrixJoinTarget: Hashable, Sendable {
    /// A room alias (`#room:server`) or room ID (`!opaque:server` or, from
    /// room version 12, `!opaque`).
    public let roomIdOrAlias: String
    /// Servers to route the join through. Only used for room IDs; the
    /// homeserver resolves an alias by itself.
    public let viaServers: [String]

    public init(roomIdOrAlias: String, viaServers: [String]) {
        self.roomIdOrAlias = roomIdOrAlias
        self.viaServers = viaServers
    }

    /// Parses a bare room address that a person typed into the join field.
    ///
    /// Accepts `#alias:server` and `!roomid:server`, optionally followed by
    /// `?via=a&via=b`. Anything else returns `nil`.
    public init?(parsing input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        self.init(identifierAndQuery: trimmed)
    }

    /// Splits `identifier?via=…` and validates the identifier.
    private init?(identifierAndQuery value: String) {
        let parts = value.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let head = parts.first else { return nil }

        let identifier = String(head)

        var via: [String] = []
        if parts.count == 2 {
            for item in parts[1].split(separator: "&") {
                let pair = item.split(separator: "=", maxSplits: 1)
                guard pair.count == 2, pair[0] == "via" else { continue }
                let server = String(pair[1]).removingPercentEncoding ?? String(pair[1])
                if !server.isEmpty { via.append(server) }
            }
        }

        self.init(identifier: identifier, via: via)
    }

    /// A room alias or room ID with its `via` servers, as a parser gave them.
    /// A room ID without `via` routes through its own server.
    public init?(identifier rawIdentifier: String, via: [String]) {
        let identifier = rawIdentifier.removingPercentEncoding ?? rawIdentifier
        guard !identifier.contains(where: \.isWhitespace) else { return nil }

        if identifier.hasPrefix("#") {
            guard Self.hasLocalpartAndServer(identifier) else { return nil }
            self.init(roomIdOrAlias: identifier, viaServers: via)
        } else if identifier.hasPrefix("!") {
            guard identifier.count > 1 else { return nil }
            // A room ID without `via` still routes through its own server
            // when it names one. Room version 12 IDs carry no server, and the
            // join then relies on the homeserver already knowing the room.
            var servers = via
            if servers.isEmpty, let server = Self.serverPart(of: identifier) {
                servers = [server]
            }
            self.init(roomIdOrAlias: identifier, viaServers: servers)
        } else {
            return nil
        }
    }

    private static func hasLocalpartAndServer(_ identifier: String) -> Bool {
        guard let colon = identifier.firstIndex(of: ":") else { return false }
        let localpart = identifier[identifier.index(after: identifier.startIndex) ..< colon]
        let server = identifier[identifier.index(after: colon)...]
        return !localpart.isEmpty && !server.isEmpty
    }

    private static func serverPart(of identifier: String) -> String? {
        guard let colon = identifier.firstIndex(of: ":") else { return nil }
        let server = identifier[identifier.index(after: colon)...]
        return server.isEmpty ? nil : String(server)
    }
}
