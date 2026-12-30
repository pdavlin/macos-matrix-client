// asc-set-whats-new.swift (MATRIX-337)
//
// Sets the "What to Test" text of a TestFlight build through the App Store
// Connect API. The TestFlight workflow runs it after the upload and before
// the step that adds the build to the internal group, so that the testers
// get the build with its notes, and once more after the group add if the
// first run did not set the text (for example when the build was not VALID
// in time). ci/testflight-notes.swift writes the text.
//
// Steps: read the text from WHATS_NEW_PATH, wait until the build exists and
// its processing state is VALID (the same query as
// ci/asc-add-build-to-group.swift), then set the en-US betaBuildLocalization
// of the build (attribute whatsNew): PATCH it if it exists, else POST a new
// one. The result goes to stdout and to $GITHUB_STEP_SUMMARY. When the text
// is set, the step output `set` is `true` ($GITHUB_OUTPUT).
//
// The upload has already happened when this runs, so every error is a
// warning in the step summary and the exit status is 0.
//
// Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (the .p8 file),
// ASC_APP_ID, BUILD_NUMBER, MARKETING_VERSION, WHATS_NEW_PATH. Optional:
// POLL_TIMEOUT_SECONDS (default 900), POLL_INTERVAL_SECONDS (default 30).
//
// The script never prints the key, a token, or a request header.
//
// Usage:
//   swiftc -O -o whats-new ci/asc-set-whats-new.swift && ./whats-new
//   ./whats-new --self-test   (checks a token and the request bodies offline)

import CryptoKit
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

/// The locale of the text.
let whatsNewLocale = "en-US"
/// TestFlight's limit for "What to Test" (UTF-16 code units, to be safe).
let whatsNewLimit = 4000

// MARK: - JWT (the same as ci/asc-add-build-to-group.swift)

struct JWTHeader: Codable {
    let alg: String
    let kid: String
    let typ: String
}

struct JWTClaims: Codable {
    let iss: String
    let iat: Int
    let exp: Int
    let aud: String
}

struct TokenMaker {
    let keyID: String
    let issuerID: String
    let key: P256.Signing.PrivateKey

    /// Apple accepts a lifetime of at most 20 minutes.
    static let lifetime: TimeInterval = 15 * 60

    func make(now: Date = Date()) throws -> String {
        let iat = Int(now.timeIntervalSince1970)
        let header = JWTHeader(alg: "ES256", kid: keyID, typ: "JWT")
        let claims = JWTClaims(iss: issuerID, iat: iat, exp: iat + Int(Self.lifetime), aud: "appstoreconnect-v1")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let signingInput = try base64URL(encoder.encode(header)) + "." + base64URL(encoder.encode(claims))
        // The raw representation is r || s (64 bytes), the JOSE form of ES256.
        let signature = try key.signature(for: Data(signingInput.utf8)).rawRepresentation
        return signingInput + "." + base64URL(signature)
    }
}

func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func base64URLDecode(_ text: Substring) -> Data? {
    var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
    return Data(base64Encoded: base64)
}

// MARK: - API types

struct Resource<Attributes: Decodable>: Decodable {
    let id: String
    let attributes: Attributes?
}

struct ResourceList<Attributes: Decodable>: Decodable {
    let data: [Resource<Attributes>]
}

struct BuildAttributes: Decodable {
    let version: String?
    let processingState: String?
}

struct BetaBuildLocalizationAttributes: Decodable {
    let whatsNew: String?
    let locale: String?
}

enum ScriptError: Error, CustomStringConvertible {
    case missingEnvironment(String)
    case http(method: String, path: String, status: Int, body: String)
    case failed(String)

    var description: String {
        switch self {
        case let .missingEnvironment(name):
            "The environment variable \(name) is not set."
        case let .http(method, path, status, body):
            "\(method) \(path) returned HTTP \(status): \(body)"
        case let .failed(message):
            message
        }
    }
}

/// An API error body on one line, for the log and the step summary.
func bodyText(_ data: Data) -> String {
    (String(bytes: data, encoding: .utf8) ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

// MARK: - Client

final class ASCClient {
    let tokens: TokenMaker
    let base = "https://api.appstoreconnect.apple.com"
    private var token: (value: String, made: Date)?

    init(tokens: TokenMaker) {
        self.tokens = tokens
    }

    /// A token lives 15 minutes. Make a new one when the current one is 10 minutes old.
    private func currentToken() throws -> String {
        if let token, Date().timeIntervalSince(token.made) < 10 * 60 {
            return token.value
        }
        let value = try tokens.make()
        if ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" {
            print("::add-mask::\(value)")
        }
        token = (value, Date())
        return value
    }

    /// Sends one request. Retries a 429, a 5xx, or a network error up to two times.
    func send(_ method: String, _ path: String, query: [(String, String)] = [], body: Data? = nil) async throws -> (Int, Data) {
        var components = URLComponents(string: base + path)
        if !query.isEmpty {
            components?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        guard let url = components?.url else {
            throw ScriptError.failed("Bad URL for \(path).")
        }
        var attempt = 0
        while true {
            attempt += 1
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = 60
            try request.setValue("Bearer \(currentToken())", forHTTPHeaderField: "Authorization")
            if let body {
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 429 || status >= 500, attempt < 3 {
                    print("\(method) \(path): HTTP \(status), retry \(attempt) of 2.")
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 10_000_000_000)
                    continue
                }
                return (status, data)
            } catch let error as URLError where attempt < 3 {
                print("\(method) \(path): \(error.localizedDescription), retry \(attempt) of 2.")
                try await Task.sleep(nanoseconds: UInt64(attempt) * 10_000_000_000)
            }
        }
    }

    func get<T: Decodable>(_ type: T.Type, _ path: String, query: [(String, String)] = []) async throws -> T {
        let (status, data) = try await send("GET", path, query: query)
        guard status == 200 else {
            throw ScriptError.http(method: "GET", path: path, status: status, body: bodyText(data))
        }
        return try JSONDecoder().decode(type, from: data)
    }
}

// MARK: - Summary

var summary = ["### TestFlight What to Test (MATRIX-337)"]

func report(_ line: String) {
    print(line)
    summary.append(line)
}

func writeSummary() {
    guard let path = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"], !path.isEmpty,
          let handle = FileHandle(forWritingAtPath: path) else { return }
    handle.seekToEndOfFile()
    handle.write(Data(("\n" + summary.joined(separator: "\n") + "\n").utf8))
    handle.closeFile()
}

/// Writes `set=true` to $GITHUB_OUTPUT, so that the workflow skips the second try.
func writeSetOutput() {
    guard let path = ProcessInfo.processInfo.environment["GITHUB_OUTPUT"], !path.isEmpty,
          let handle = FileHandle(forWritingAtPath: path) else { return }
    handle.seekToEndOfFile()
    handle.write(Data("set=true\n".utf8))
    handle.closeFile()
}

// MARK: - Steps

struct Config {
    let keyID: String
    let issuerID: String
    let keyPath: String
    let appID: String
    let buildNumber: String
    let marketingVersion: String
    let whatsNewPath: String
    let timeout: TimeInterval
    let interval: TimeInterval

    static func fromEnvironment() throws -> Config {
        let env = ProcessInfo.processInfo.environment
        func value(_ name: String) throws -> String {
            guard let value = env[name], !value.isEmpty else { throw ScriptError.missingEnvironment(name) }
            return value
        }
        return try Config(
            keyID: value("ASC_KEY_ID"),
            issuerID: value("ASC_ISSUER_ID"),
            keyPath: value("ASC_KEY_PATH"),
            appID: value("ASC_APP_ID"),
            buildNumber: value("BUILD_NUMBER"),
            marketingVersion: value("MARKETING_VERSION"),
            whatsNewPath: value("WHATS_NEW_PATH"),
            timeout: env["POLL_TIMEOUT_SECONDS"].flatMap(TimeInterval.init) ?? 900,
            interval: env["POLL_INTERVAL_SECONDS"].flatMap(TimeInterval.init) ?? 30
        )
    }
}

/// The text, cut to the limit with "…". Nil when the file is missing or empty.
func readWhatsNew(path: String) -> String? {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
          !text.isEmpty else { return nil }
    return cutWhatsNew(text)
}

func cutWhatsNew(_ text: String) -> String {
    guard text.utf16.count > whatsNewLimit else { return text }
    var short = ""
    for character in text where short.utf16.count + character.utf16.count < whatsNewLimit {
        short.append(character)
    }
    return short + "…"
}

/// Waits until the build exists and its processing state is VALID.
func waitForBuild(_ client: ASCClient, _ config: Config) async throws -> String {
    let deadline = Date().addingTimeInterval(config.timeout)
    let query = [
        ("filter[app]", config.appID),
        ("filter[version]", config.buildNumber),
        ("filter[preReleaseVersion.version]", config.marketingVersion),
        ("fields[builds]", "version,processingState"),
        ("limit", "5"),
    ]
    while true {
        do {
            let list = try await client.get(ResourceList<BuildAttributes>.self, "/v1/builds", query: query)
            if let build = list.data.first {
                let state = build.attributes?.processingState ?? "unknown"
                switch state {
                case "VALID":
                    return build.id
                case "FAILED", "INVALID":
                    throw ScriptError.failed("Build \(config.buildNumber) (\(build.id)) has the processing state \(state).")
                default:
                    print("Build \(config.buildNumber) (\(build.id)): processing state \(state). Waiting.")
                }
            } else {
                print("Build \(config.buildNumber) is not in App Store Connect yet. Waiting.")
            }
        } catch let error as ScriptError {
            if case .failed = error { throw error }
            print("The build query failed: \(error). Trying again.")
        }
        if Date() > deadline {
            throw ScriptError.failed("Build \(config.buildNumber) did not become VALID in \(Int(config.timeout)) s.")
        }
        try await Task.sleep(nanoseconds: UInt64(config.interval * 1_000_000_000))
    }
}

/// POST /v1/betaBuildLocalizations: a new localization of the build.
func createBody(buildID: String, text: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "data": [
            "type": "betaBuildLocalizations",
            "attributes": ["locale": whatsNewLocale, "whatsNew": text],
            "relationships": ["build": ["data": ["type": "builds", "id": buildID]]],
        ],
    ])
}

/// PATCH /v1/betaBuildLocalizations/{id}: the update request has whatsNew only.
func updateBody(localizationID: String, text: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "data": ["type": "betaBuildLocalizations", "id": localizationID, "attributes": ["whatsNew": text]],
    ])
}

typealias Localization = Resource<BetaBuildLocalizationAttributes>

/// All localizations of the build.
func localizations(_ client: ASCClient, buildID: String) async throws -> [Localization] {
    try await client.get(
        ResourceList<BetaBuildLocalizationAttributes>.self,
        "/v1/builds/\(buildID)/betaBuildLocalizations",
        query: [("fields[betaBuildLocalizations]", "whatsNew,locale"), ("limit", "50")]
    ).data
}

func english(_ list: [Localization]) -> Localization? {
    list.first { $0.attributes?.locale == whatsNewLocale }
}

/// The localization to PATCH after a refused POST: en-US, else the only one.
func fallbackLocalization(_ list: [Localization]) -> Localization? {
    english(list) ?? (list.count == 1 ? list.first : nil)
}

/// The locales on one line, for the step summary.
func localeList(_ list: [Localization]) -> String {
    list.isEmpty ? "none" : list.map { $0.attributes?.locale ?? "unknown" }.joined(separator: ", ")
}

func patch(_ client: ASCClient, localizationID: String, text: String) async throws {
    let path = "/v1/betaBuildLocalizations/\(localizationID)"
    let (status, data) = try await client.send("PATCH", path, body: updateBody(localizationID: localizationID, text: text))
    guard status == 200 else {
        throw ScriptError.http(method: "PATCH", path: path, status: status, body: bodyText(data))
    }
}

/// PATCH the en-US localization if it exists, else POST a new one. On an
/// HTTP 409 or 422 (Apple documents 409 as "not valid"; it can mean that a
/// localization exists), read again, write the locales to the summary, and
/// PATCH the en-US one, else the only one.
func setWhatsNew(_ client: ASCClient, buildID: String, text: String) async throws -> String {
    if let existing = try await english(localizations(client, buildID: buildID)) {
        try await patch(client, localizationID: existing.id, text: text)
        return "updated the \(whatsNewLocale) localization `\(existing.id)`"
    }
    let path = "/v1/betaBuildLocalizations"
    let (status, data) = try await client.send("POST", path, body: createBody(buildID: buildID, text: text))
    if status == 201 {
        return "made a new \(whatsNewLocale) localization"
    }
    if status == 409 || status == 422 {
        let list = try await localizations(client, buildID: buildID)
        report("- Localizations of the build after HTTP \(status) on POST: \(localeList(list))")
        if let existing = fallbackLocalization(list) {
            try await patch(client, localizationID: existing.id, text: text)
            return "updated the \(existing.attributes?.locale ?? "unknown") localization `\(existing.id)` after HTTP \(status)"
        }
    }
    throw ScriptError.http(method: "POST", path: path, status: status, body: bodyText(data))
}

func run() async throws {
    let config = try Config.fromEnvironment()
    guard let text = readWhatsNew(path: config.whatsNewPath) else {
        throw ScriptError.failed("No text in \(config.whatsNewPath) (see the step \"Make the What to Test notes\").")
    }
    let key = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: config.keyPath, encoding: .utf8))
    let client = ASCClient(tokens: TokenMaker(keyID: config.keyID, issuerID: config.issuerID, key: key))
    let buildID = try await waitForBuild(client, config)
    report("- Build \(config.buildNumber) (`\(buildID)`) is VALID")
    // A localization request soon after VALID can fail: try again once.
    do {
        try await report("- What to Test: \(setWhatsNew(client, buildID: buildID, text: text)) (\(text.utf16.count) characters)")
    } catch {
        print("What to Test was not set (\(error)). Trying again in \(Int(config.interval)) s.")
        try await Task.sleep(nanoseconds: UInt64(config.interval * 1_000_000_000))
        try await report("- What to Test: \(setWhatsNew(client, buildID: buildID, text: text)) (\(text.utf16.count) characters)")
    }
    writeSetOutput()
}

// MARK: - Self-test

/// Checks a token, the request bodies, and the cut offline.
func selfTest() throws {
    func object(_ data: Data) throws -> [String: Any] {
        try (JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [String: Any] ?? [:]
    }
    let key = P256.Signing.PrivateKey()
    let token = try TokenMaker(keyID: "TESTKEY123", issuerID: "issuer", key: key).make()
    let parts = token.split(separator: ".", omittingEmptySubsequences: false)
    let signature = parts.count == 3 ? base64URLDecode(parts[2]).flatMap { try? P256.Signing.ECDSASignature(rawRepresentation: $0) } : nil
    let signed = signature.map { key.publicKey.isValidSignature($0, for: Data("\(parts[0]).\(parts[1])".utf8)) } ?? false
    let header = parts.first.flatMap(base64URLDecode).flatMap { try? JSONDecoder().decode(JWTHeader.self, from: $0) }

    let text = "Build 171.1 (62f34bd).\nMATRIX-337: \"notes\" with `quotes`"
    let create = try object(createBody(buildID: "BUILD1", text: text))
    let attributes = create["attributes"] as? [String: Any] ?? [:]
    let build = ((create["relationships"] as? [String: Any])?["build"] as? [String: Any])?["data"] as? [String: Any] ?? [:]
    let update = try object(updateBody(localizationID: "LOC1", text: text))
    let updateAttributes = update["attributes"] as? [String: Any] ?? [:]
    let long = String(repeating: "😀", count: 3000)
    func local(_ id: String, _ locale: String) -> Localization {
        Localization(id: id, attributes: BetaBuildLocalizationAttributes(whatsNew: nil, locale: locale))
    }
    let (us, gb, de) = (local("US", "en-US"), local("GB", "en-GB"), local("DE", "de-DE"))
    let checks: [(String, Bool)] = [
        ("token: ES256 header with the key id", header?.alg == "ES256" && header?.kid == "TESTKEY123"),
        ("token: signature verifies", signed),
        ("create: type betaBuildLocalizations", create["type"] as? String == "betaBuildLocalizations"),
        ("create: locale en-US", attributes["locale"] as? String == "en-US"),
        ("create: whatsNew is the text", attributes["whatsNew"] as? String == text),
        ("create: build relationship", build["type"] as? String == "builds" && build["id"] as? String == "BUILD1"),
        ("update: id and type", update["id"] as? String == "LOC1" && update["type"] as? String == "betaBuildLocalizations"),
        ("update: whatsNew only", updateAttributes.keys.sorted() == ["whatsNew"] && updateAttributes["whatsNew"] as? String == text),
        ("fallback: en-US among others", fallbackLocalization([gb, us, de])?.id == "US"),
        ("fallback: the only localization", fallbackLocalization([gb])?.id == "GB" && english([gb]) == nil),
        ("fallback: none of two others", fallbackLocalization([gb, de]) == nil && fallbackLocalization([]) == nil),
        ("locales for the summary", localeList([gb, de]) == "en-GB, de-DE" && localeList([]) == "none"),
        ("cut: short text as is", cutWhatsNew(text) == text),
        ("cut: at most 4000 UTF-16", cutWhatsNew(long).utf16.count <= whatsNewLimit && cutWhatsNew(long).hasSuffix("…")),
    ]
    for (name, passed) in checks {
        print("\(passed ? "PASS" : "FAIL"): \(name)")
    }
    guard checks.allSatisfy(\.1) else { throw ScriptError.failed("Self-test failed.") }
    print("Self-test passed.")
}

// MARK: - Main

if CommandLine.arguments.dropFirst().first == "--self-test" {
    do {
        try selfTest()
    } catch {
        print("error: \(error)")
        exit(1)
    }
    exit(0)
}

do {
    try await run()
} catch {
    report("- **Warning:** What to Test was not set: \(error)")
    report("- The build is in App Store Connect without notes. This does not stop the run.")
    print("::warning title=TestFlight What to Test::\(error)")
}

writeSummary()
exit(0)
