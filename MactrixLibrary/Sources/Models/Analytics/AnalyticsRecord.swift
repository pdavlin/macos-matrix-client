import Foundation

/// One stored event, in the ingest API's shape (MATRIX-330).
public struct AnalyticsRecord: Equatable, Sendable, Codable {
    /// The event's UUID. The ingest API is idempotent on it.
    public let id: UUID
    /// Unix time in milliseconds.
    public let ts: Int64
    public let sessionID: UUID
    public let name: String
    public let props: [String: AnalyticsValue]

    public init(id: UUID = UUID(), ts: Int64, sessionID: UUID, name: String, props: [String: AnalyticsValue]) {
        self.id = id
        self.ts = ts
        self.sessionID = sessionID
        self.name = name
        self.props = props
    }

    public init(_ event: AnalyticsEvent, at date: Date, sessionID: UUID, id: UUID = UUID()) {
        self.init(id: id, ts: Self.unixMilliseconds(date), sessionID: sessionID, name: event.name.rawValue, props: event.props)
    }

    public static func unixMilliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    enum CodingKeys: String, CodingKey {
        case id, ts, name, props
        case sessionID = "session_id"
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // Lowercase, as the story's examples write a UUID.
        try container.encode(id.uuidString.lowercased(), forKey: .id)
        try container.encode(ts, forKey: .ts)
        try container.encode(sessionID.uuidString.lowercased(), forKey: .sessionID)
        try container.encode(name, forKey: .name)
        try container.encode(props, forKey: .props)
    }
}

/// The platform of a batch.
public enum AnalyticsPlatform: String, Sendable, Codable {
    case mac, ios

    /// The platform of this build.
    public static var current: AnalyticsPlatform {
        #if os(macOS)
            .mac
        #else
            .ios
        #endif
    }
}

/// The facts of the app that every batch carries.
public struct AnalyticsAppContext: Equatable, Sendable {
    public let platform: AnalyticsPlatform
    public let appVersion: String
    public let build: String
    public let osVersion: String

    public init(platform: AnalyticsPlatform, appVersion: String, build: String, osVersion: String) {
        self.platform = platform
        self.appVersion = appVersion
        self.build = build
        self.osVersion = osVersion
    }

    /// The facts of the running app, from its bundle and the OS.
    public static func current(bundle: Bundle = .main) -> AnalyticsAppContext {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = version.patchVersion == 0
            ? "\(version.majorVersion).\(version.minorVersion)"
            : "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        return AnalyticsAppContext(
            platform: .current,
            appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            osVersion: osVersion
        )
    }
}

/// The body of `POST /round/v1/events`.
struct AnalyticsEventBatch: Encodable {
    let deviceID: String
    let context: AnalyticsAppContext
    let events: [AnalyticsRecord]

    enum CodingKeys: String, CodingKey {
        case events, platform, build
        case deviceID = "device_id"
        case appVersion = "app_version"
        case osVersion = "os_version"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // The server takes 1 to 64 code points in each device field.
        try container.encode(AnalyticsValidation.deviceField(deviceID), forKey: .deviceID)
        try container.encode(context.platform, forKey: .platform)
        try container.encode(AnalyticsValidation.deviceField(context.appVersion), forKey: .appVersion)
        try container.encode(AnalyticsValidation.deviceField(context.build), forKey: .build)
        try container.encode(AnalyticsValidation.deviceField(context.osVersion), forKey: .osVersion)
        try container.encode(events, forKey: .events)
    }
}
