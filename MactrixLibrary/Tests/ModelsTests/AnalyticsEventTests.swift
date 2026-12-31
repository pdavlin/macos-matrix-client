import Foundation
@testable import Models
import Testing

/// MATRIX-330: every event case encodes to a name and props that the
/// ingest API takes, and no case can carry free text.
struct AnalyticsEventTests {
    private static let room = AnalyticsID("!room:davlin.io")
    private static let visitID = UUID(uuid: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16))

    /// One sample of each case. The switch is over every name, so a new
    /// case (which needs a new name) does not compile without a sample.
    static func sample(_ name: AnalyticsEvent.Name) -> AnalyticsEvent {
        switch name {
        case .appLaunch: .appLaunch(cold: true, msToChatList: 1200)
        case .appForeground: .appForeground(backgroundMs: 90000)
        case .appBackground: .appBackground(activeMs: 5000)
        case .syncState: .syncState(state: .offline, previous: .running, msInPrevious: 30000)
        case .roomOpen:
            .roomOpen(roomID: room, visitID: visitID, source: .quickSwitcher, network: .slack, unread: 3, mentions: 1, msToFirstRows: 120)
        case .roomClose: .roomClose(roomID: room, visitID: visitID, dwellMs: 9000, sent: 0, backPages: 2)
        case .messageSend: .messageSend(roomID: room, kind: .threadReply, length: 42, msToAck: nil)
        case .messageSendFailed:
            .messageSendFailed(roomID: room, kind: .media, reason: AnalyticsErrorCode(AnalyticsSendAckTracker.FailureCode.recoverable))
        case .messageEditOwn: .messageEditOwn(roomID: room, secondsSinceSend: 12)
        case .messageRedactOwn: .messageRedactOwn(roomID: room, secondsSinceSend: nil)
        case .timelineBackPaginate: .timelineBackPaginate(roomID: room, ms: 800, result: .end)
        case .readMark: .readMark(roomID: room, action: .read, source: .menu)
        case .searchRun: .searchRun(surface: .quickSwitcher, queryLength: 5, results: 7, ms: 300)
        case .searchOpenResult: .searchOpenResult(index: 2)
        case .commandInvoke: .commandInvoke(command: .nextUnreadChat, via: .shortcut)
        case .notificationOpen: .notificationOpen(roomID: room, kind: .threadReply)
        case .notificationAction: .notificationAction(action: .markRead)
        case .error: .error(area: .decryption, code: AnalyticsErrorCode(UnableToDecryptCause.unknownDevice))
        case .feedbackSent: .feedbackSent(hasScreenshot: true, length: 120)
        case .linkPreviewFetch: .linkPreviewFetch(result: .noMetadata)
        }
    }

    static var samples: [AnalyticsEvent] {
        AnalyticsEvent.Name.allCases.map(sample)
    }

    @Test func eachSampleHasItsName() {
        for name in AnalyticsEvent.Name.allCases {
            #expect(Self.sample(name).name == name)
        }
    }

    /// `^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$`, at most 64 characters.
    @Test func everyNameIsValid() throws {
        let pattern = try Regex("^[a-z][a-z0-9_]*(\\.[a-z][a-z0-9_]*)+$")
        for name in AnalyticsEvent.Name.allCases {
            #expect(name.rawValue.unicodeScalars.count <= 64)
            #expect(name.rawValue.wholeMatch(of: pattern) != nil, "bad name \(name.rawValue)")
            #expect(AnalyticsValidation.isName(name.rawValue))
        }
    }

    /// Flat scalar props, snake-case keys, strings of at most 256
    /// characters.
    @Test func everyCaseEncodesToFlatProps() throws {
        let key = try Regex("^[a-z][a-z0-9_]*$")
        for event in Self.samples {
            #expect(!event.props.isEmpty, "\(event.name) has no props")
            for (name, value) in event.props {
                #expect(name.wholeMatch(of: key) != nil)
                if case let .string(text) = value {
                    #expect(text.unicodeScalars.count <= AnalyticsValue.maxStringLength)
                }
            }
            // The JSON is a flat object: no value is an object or an array.
            let data = try JSONEncoder().encode(event.props)
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            for value in object.values {
                #expect(!(value is [Any]) && !(value is [String: Any]))
            }
        }
    }

    /// Every sample passes the server's rules, checked as the server
    /// checks them.
    @Test func everySampleIsValid() {
        for event in Self.samples {
            let record = AnalyticsRecord(event, at: Date(), sessionID: UUID())
            #expect(AnalyticsValidation.problem(in: record) == nil, "\(event.name)")
        }
    }

    /// The server's rules, with lengths in code points.
    @Test func theValidationRules() {
        let now = AnalyticsRecord.unixMilliseconds(Date())
        func check(_ name: String = "app.launch", ts: Int64? = nil, props: [String: AnalyticsValue] = [:]) -> AnalyticsValidation.Problem? {
            AnalyticsValidation.problem(in: AnalyticsRecord(ts: ts ?? now, sessionID: UUID(), name: name, props: props))
        }
        #expect(check() == nil)
        #expect(check("error") == .name)
        #expect(check("App.launch") == .name)
        #expect(check("app..launch") == .name)
        #expect(check("app.\(String(repeating: "a", count: 61))") == .name)
        #expect(check(ts: 1_500_000_000_000) == .timestamp)
        #expect(check(ts: 4_200_000_000_000) == .timestamp)
        #expect(check(props: ["Bad": .integer(1)]) == .key)
        #expect(check(props: [String(repeating: "k", count: 65): .integer(1)]) == .key)
        let many = Dictionary(uniqueKeysWithValues: (0 ..< 65).map { ("k\($0)", AnalyticsValue.integer(1)) })
        #expect(check(props: many) == .tooManyKeys)
        #expect(check(props: ["s": .string("a\u{0}b")]) == .string)
        // 256 code points pass, 257 do not: "e" + U+0301 is one
        // Character of two code points, 129 of them are 258.
        #expect(check(props: ["s": .string(String(repeating: "a", count: 256))]) == nil)
        let combining = String(repeating: "e\u{301}", count: 129)
        #expect(combining.count == 129)
        #expect(check(props: ["s": .string(combining)]) == .string)
    }

    /// Device fields are 1 to 64 code points.
    @Test func deviceFieldsAreClamped() {
        #expect(AnalyticsValidation.deviceField("") == "unknown")
        #expect(AnalyticsValidation.deviceField("  \t\n") == "unknown")
        #expect(AnalyticsValidation.deviceField("ABCDEF") == "ABCDEF")
        #expect(AnalyticsValidation.deviceField(String(repeating: "d", count: 80)).unicodeScalars.count == 64)
    }

    /// A nil value is left out: the batch never has a JSON null.
    @Test func aNilPropIsLeftOut() throws {
        let events: [AnalyticsEvent] = [
            .syncState(state: .running, previous: nil, msInPrevious: nil),
            .messageSend(roomID: Self.room, kind: .text, length: nil, msToAck: nil),
            .roomOpen(roomID: Self.room, visitID: Self.visitID, source: .sidebar, network: nil, unread: 0, mentions: 0, msToFirstRows: nil),
        ]
        for event in events {
            #expect(!event.props.values.contains(.null))
            let record = AnalyticsRecord(event, at: Date(timeIntervalSince1970: 1), sessionID: UUID())
            let json = try #require(String(bytes: JSONEncoder().encode(record), encoding: .utf8))
            #expect(!json.contains("null"))
        }
        #expect(AnalyticsEvent.syncState(state: .running, previous: nil, msInPrevious: nil).props.keys.sorted() == ["state"])
    }

    @Test func roomOpenProps() {
        let props = Self.sample(.roomOpen).props
        #expect(props["room_id"] == .string("!room:davlin.io"))
        #expect(props["source"] == .string("quick_switcher"))
        #expect(props["network"] == .string("slack"))
        #expect(props["ms_to_first_rows"] == .integer(120))
        #expect(props["visit_id"] == .string("01020304-0506-0708-090a-0b0c0d0e0f10"))
    }

    @Test func aRoomWithNoBridgeIsMatrix() {
        let event = AnalyticsEvent.roomOpen(
            roomID: Self.room,
            visitID: Self.visitID,
            source: .sidebar,
            network: nil,
            unread: 0,
            mentions: 0,
            msToFirstRows: nil
        )
        #expect(event.props["network"] == .string("matrix"))
        #expect(event.props["ms_to_first_rows"] == nil)
    }

    /// The content rule (metadata only): no case has a `String` associated
    /// value. IDs are `AnalyticsID` and codes `AnalyticsErrorCode`, and
    /// enumerated values are enums with raw values.
    @Test func noCaseTakesAString() {
        for event in Self.samples {
            for value in Self.associatedValues(of: event) {
                let type = type(of: value)
                #expect(type != String.self && type != String?.self && type != Substring.self, "\(event.name) takes a String")
            }
        }
    }

    private static func associatedValues(of event: AnalyticsEvent) -> [Any] {
        guard let payload = Mirror(reflecting: event).children.first?.value else { return [] }
        let mirror = Mirror(reflecting: payload)
        return mirror.displayStyle == .tuple ? mirror.children.map(\.value) : [payload]
    }

    // MARK: Error codes

    private enum SampleError: Error {
        case generic(msg: String)
        case plain
    }

    /// A code is the case label, never the message.
    @Test func anErrorCodeHasNoMessage() {
        let code = AnalyticsErrorCode(error: SampleError.generic(msg: "secret reply text"))
        #expect(code.rawValue == "SampleError.generic")
        #expect(AnalyticsErrorCode(error: SampleError.plain).rawValue == "SampleError.plain")
    }

    @Test func anNSErrorCodeIsItsDomainAndNumber() {
        let error = NSError(
            domain: NSURLErrorDomain,
            code: -1009,
            userInfo: [NSLocalizedDescriptionKey: "The Internet connection appears to be offline."]
        )
        #expect(AnalyticsErrorCode(error: error).rawValue == "NSURLErrorDomain.-1009")
    }

    /// A struct error such as `URLError` keeps its code: no connection and
    /// a timeout differ.
    @Test func aStructErrorKeepsItsCode() {
        #expect(AnalyticsErrorCode(error: URLError(.notConnectedToInternet)).rawValue == "NSURLErrorDomain.-1009")
        #expect(AnalyticsErrorCode(error: URLError(.timedOut)).rawValue == "NSURLErrorDomain.-1001")
    }

    /// Free text cannot pass as an ID: only a value with a Matrix sigil.
    @Test func anIDNeedsAMatrixSigil() {
        #expect(AnalyticsID("!room:davlin.io").rawValue == "!room:davlin.io")
        #expect(AnalyticsID("!roomv12").rawValue == "!roomv12")
        #expect(AnalyticsID("$event").rawValue == "$event")
        #expect(AnalyticsID("@patrick:davlin.io").rawValue == "@patrick:davlin.io")
        #expect(AnalyticsID("#alias:davlin.io").rawValue == "#alias:davlin.io")
        #expect(AnalyticsID("hello there").rawValue == "invalid")
        #expect(AnalyticsID("").rawValue == "invalid")
    }

    // MARK: Records

    @Test func aRecordEncodesInTheAPIShape() throws {
        let id = try #require(UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
        let session = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let record = AnalyticsRecord(.searchOpenResult(index: 2), at: Date(timeIntervalSince1970: 1.5), sessionID: session, id: id)
        let data = try JSONEncoder().encode(record)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["id"] as? String == "6f9619ff-8b86-d011-b42d-00c04fc964ff")
        #expect(object["ts"] as? Int == 1500)
        #expect(object["session_id"] as? String == "00000000-0000-0000-0000-000000000001")
        #expect(object["name"] as? String == "search.open_result")
        #expect((object["props"] as? [String: Any])?["index"] as? Int == 2)
    }
}
