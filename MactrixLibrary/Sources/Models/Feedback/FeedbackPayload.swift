import Foundation

/// The signed-in account that sends a feedback report (MATRIX-331): the
/// report goes only with this user's token, and carries this device.
public struct FeedbackAccount: Equatable, Sendable {
    public let userID: String
    public let deviceID: String

    public init(userID: String, deviceID: String) {
        self.userID = userID
        self.deviceID = deviceID
    }
}

/// The facts of one report beside the form's: its ID, its time, the
/// account, and the app (MATRIX-331).
public struct FeedbackEnvelope: Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public let account: FeedbackAccount
    public let app: AnalyticsAppContext

    public init(id: UUID = UUID(), date: Date, account: FeedbackAccount, app: AnalyticsAppContext) {
        self.id = id
        self.date = date
        self.account = account
        self.app = app
    }
}

/// What the user sends from the form (MATRIX-331).
public struct FeedbackDraft: Equatable, Sendable {
    /// The typed text: the only free text of the API.
    public let text: String
    /// A PNG of the app's own window, or nil.
    public let screenshotPNG: Data?
    public let context: FeedbackContext

    public init(text: String, screenshotPNG: Data?, context: FeedbackContext) {
        self.text = text
        self.screenshotPNG = screenshotPNG
        self.context = context
    }
}

/// The body of `POST /round/v1/feedback` (MATRIX-329, MATRIX-331), and the
/// rules that keep it inside the server's limits.
///
/// A size limit is in bytes (MiB). A length limit counts Unicode code points
/// (`unicodeScalars.count`), as the server counts.
public enum FeedbackPayload {
    /// The server's limit of the whole body: 12 MiB.
    public static let maxBodyBytes = 12 * 1024 * 1024
    /// The server's limit of the decoded PNG: 8 MiB.
    public static let maxScreenshotBytes = 8 * 1024 * 1024
    public static let maxTextLength = 10000
    public static let maxRecentEvents = 200
    /// The first 8 bytes of every PNG file.
    public static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    /// The text as it goes: with no NUL, which the server refuses.
    public static func cleanText(_ text: String) -> String {
        text.contains("\u{0}") ? text.filter { $0 != "\u{0}" } : text
    }

    /// Whether the server takes `text`: 1 to 10000 code points, not only
    /// white space.
    public static func isSendable(_ text: String) -> Bool {
        let clean = cleanText(text)
        return !clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && clean.unicodeScalars.count <= maxTextLength
    }

    /// Whether `png` is a PNG that the server takes: the signature, and at
    /// most 8 MiB.
    public static func isAcceptedScreenshot(_ png: Data) -> Bool {
        png.count <= maxScreenshotBytes && png.starts(with: pngSignature)
    }

    /// The scales that `fittedScreenshot` tries, largest first.
    public static let screenshotScales: [Double] = [1, 0.75, 0.5, 0.35, 0.25]

    /// The first PNG of `render` that the server takes, at the scales of
    /// `screenshotScales` (1 is the window's own pixels). Nil when none
    /// fits in 8 MiB or none renders.
    public static func fittedScreenshot(_ render: (Double) -> Data?) -> Data? {
        for scale in screenshotScales {
            if let png = render(scale), isAcceptedScreenshot(png) { return png }
        }
        return nil
    }

    /// The JSON body, or nil when the text is not sendable or the body does
    /// not encode.
    ///
    /// - The context keeps only the keys and strings that the server takes.
    /// - The newest 200 events go, and an event that breaks a rule is left
    ///   out (the server refuses the whole report for one bad event).
    /// - A screenshot that is not a PNG of at most 8 MiB is left out.
    /// - A body over 12 MiB drops the screenshot, then the older half of the
    ///   events, until it fits.
    public static func body(_ envelope: FeedbackEnvelope, draft: FeedbackDraft, recentEvents: [AnalyticsRecord]) -> Data? {
        guard isSendable(draft.text) else { return nil }
        var events = recentEvents.suffix(maxRecentEvents).filter { AnalyticsValidation.problem(in: $0) == nil }
        var screenshot = draft.screenshotPNG.flatMap { isAcceptedScreenshot($0) ? $0 : nil }
        let encoder = JSONEncoder()
        while true {
            let report = FeedbackReportBody(
                id: envelope.id,
                ts: AnalyticsRecord.unixMilliseconds(envelope.date),
                deviceID: envelope.account.deviceID,
                app: envelope.app,
                text: cleanText(draft.text),
                context: validContext(draft.context.props),
                recentEvents: Array(events),
                screenshotBase64: screenshot?.base64EncodedString()
            )
            guard let data = try? encoder.encode(report) else { return nil }
            if data.count <= maxBodyBytes { return data }
            if screenshot != nil {
                screenshot = nil
            } else if !events.isEmpty {
                events = Array(events.suffix(events.count / 2))
            } else {
                return nil
            }
        }
    }

    /// The body with no screenshot, for a 413. Nil when the body has none
    /// or does not decode.
    public static func removingScreenshot(from body: Data) -> Data? {
        guard var object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              object.removeValue(forKey: FeedbackReportBody.CodingKeys.screenshotBase64.rawValue) != nil
        else { return nil }
        return try? JSONSerialization.data(withJSONObject: object)
    }

    /// The body with no events, for the switch-off (MATRIX-331): the usage
    /// data goes, the report stays. Nil when the body has no events or does
    /// not decode.
    public static func removingRecentEvents(from body: Data) -> Data? {
        let key = FeedbackReportBody.CodingKeys.recentEvents.rawValue
        guard var object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let events = object[key] as? [Any], !events.isEmpty
        else { return nil }
        object[key] = [Any]()
        return try? JSONSerialization.data(withJSONObject: object)
    }

    /// The facts of a body for `feedback.sent`: whether it has a screenshot,
    /// and the text's length. Never the text itself.
    public static func summary(of body: Data) -> (hasScreenshot: Bool, length: Int)? {
        guard let summary = try? JSONDecoder().decode(FeedbackBodySummary.self, from: body) else { return nil }
        return (summary.screenshot != nil, summary.text.unicodeScalars.count)
    }

    /// The text of a body, for the form's line on a refused report.
    public static func text(of body: Data) -> String? {
        try? JSONDecoder().decode(FeedbackBodySummary.self, from: body).text
    }

    /// The keys and values of `props` that the server takes.
    static func validContext(_ props: [String: AnalyticsValue]) -> [String: AnalyticsValue] {
        let valid = props.filter { key, value in
            guard AnalyticsValidation.isKey(key) else { return false }
            if case let .string(text) = value { return AnalyticsValidation.isPropString(text) }
            return true
        }
        guard valid.count > AnalyticsValidation.maxKeys else { return valid }
        let kept = valid.sorted { $0.key < $1.key }.prefix(AnalyticsValidation.maxKeys)
        return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }
}

/// The JSON shape of a report.
struct FeedbackReportBody: Encodable {
    let id: UUID
    let ts: Int64
    let deviceID: String
    let app: AnalyticsAppContext
    let text: String
    let context: [String: AnalyticsValue]
    let recentEvents: [AnalyticsRecord]
    let screenshotBase64: String?

    enum CodingKeys: String, CodingKey {
        case id, ts, platform, build, text, context
        case deviceID = "device_id"
        case appVersion = "app_version"
        case osVersion = "os_version"
        case recentEvents = "recent_events"
        case screenshotBase64 = "screenshot_png_base64"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id.uuidString.lowercased(), forKey: .id)
        try container.encode(ts, forKey: .ts)
        // The server takes 1 to 64 code points in each device field.
        try container.encode(AnalyticsValidation.deviceField(deviceID), forKey: .deviceID)
        try container.encode(app.platform, forKey: .platform)
        try container.encode(AnalyticsValidation.deviceField(app.appVersion), forKey: .appVersion)
        try container.encode(AnalyticsValidation.deviceField(app.build), forKey: .build)
        try container.encode(AnalyticsValidation.deviceField(app.osVersion), forKey: .osVersion)
        try container.encode(text, forKey: .text)
        try container.encode(context, forKey: .context)
        try container.encode(recentEvents, forKey: .recentEvents)
        try container.encodeIfPresent(screenshotBase64, forKey: .screenshotBase64)
    }
}

private struct FeedbackBodySummary: Decodable {
    let text: String
    let screenshot: String?

    enum CodingKeys: String, CodingKey {
        case text
        case screenshot = "screenshot_png_base64"
    }
}
