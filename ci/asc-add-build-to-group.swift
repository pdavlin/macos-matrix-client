// asc-add-build-to-group.swift (MATRIX-281)
//
// Adds a TestFlight build to an internal beta group through the App Store
// Connect API. The TestFlight workflow runs it after the upload, because the
// group's automatic distribution does not pick up builds that xcodebuild
// uploads with an API key.
//
// Steps: wait until the build exists and its processing state is VALID, set
// the export compliance if it is unset, find the group, add the build, and
// read back the membership. The result goes to stdout and to
// $GITHUB_STEP_SUMMARY.
//
// Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (the .p8 file),
// ASC_APP_ID, BUILD_NUMBER, MARKETING_VERSION, BETA_GROUP_NAME. Optional:
// POLL_TIMEOUT_SECONDS (default 1800), POLL_INTERVAL_SECONDS (default 30),
// ADD_TIMEOUT_SECONDS (default 900, how long a refused add is tried again).
//
// The script never prints the key, a token, or a request header.
//
// Usage:
//   swiftc -O -o asc ci/asc-add-build-to-group.swift && ./asc
//   ./asc --self-test [key.p8]   (makes and checks a token offline; without
//                                 a key file it uses a new throwaway key)

import CryptoKit
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

// MARK: - JWT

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

func loadKey(path: String) throws -> P256.Signing.PrivateKey {
    let pem = try String(contentsOfFile: path, encoding: .utf8)
    return try P256.Signing.PrivateKey(pemRepresentation: pem)
}

// MARK: - API types

struct Resource<Attributes: Decodable>: Decodable {
    let id: String
    let attributes: Attributes?
}

struct ResourceList<Attributes: Decodable>: Decodable {
    let data: [Resource<Attributes>]
}

struct ResourceOne<Attributes: Decodable>: Decodable {
    let data: Resource<Attributes>
}

struct BuildAttributes: Decodable {
    let version: String?
    let processingState: String?
    let usesNonExemptEncryption: Bool?
    let expired: Bool?
}

struct BetaGroupAttributes: Decodable {
    let name: String?
    let isInternalGroup: Bool?
    let hasAccessToAllBuilds: Bool?
}

struct BuildBetaDetailAttributes: Decodable {
    let internalBuildState: String?
    let autoNotifyEnabled: Bool?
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

var summary: [String] = []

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

// MARK: - Steps

struct Config {
    let keyID: String
    let issuerID: String
    let keyPath: String
    let appID: String
    let buildNumber: String
    let marketingVersion: String
    let groupName: String
    let timeout: TimeInterval
    let interval: TimeInterval
    let addTimeout: TimeInterval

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
            groupName: value("BETA_GROUP_NAME"),
            timeout: env["POLL_TIMEOUT_SECONDS"].flatMap(TimeInterval.init) ?? 1800,
            interval: env["POLL_INTERVAL_SECONDS"].flatMap(TimeInterval.init) ?? 30,
            addTimeout: env["ADD_TIMEOUT_SECONDS"].flatMap(TimeInterval.init) ?? 900
        )
    }
}

let buildFields = "version,processingState,usesNonExemptEncryption,expired"

/// Waits until the build exists and its processing state is VALID.
func waitForBuild(_ client: ASCClient, _ config: Config) async throws -> Resource<BuildAttributes> {
    let deadline = Date().addingTimeInterval(config.timeout)
    let query = [
        ("filter[app]", config.appID),
        ("filter[version]", config.buildNumber),
        ("filter[preReleaseVersion.version]", config.marketingVersion),
        ("fields[builds]", buildFields),
        ("limit", "5"),
    ]
    while true {
        do {
            let list = try await client.get(ResourceList<BuildAttributes>.self, "/v1/builds", query: query)
            if let build = list.data.first {
                let state = build.attributes?.processingState ?? "unknown"
                switch state {
                case "VALID":
                    return build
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

/// Sets usesNonExemptEncryption to false when the build has no value.
/// The Info.plist key ITSAppUsesNonExemptEncryption NO normally sets it at upload.
func applyExportCompliance(_ client: ASCClient, _ build: Resource<BuildAttributes>) async throws {
    if let value = build.attributes?.usesNonExemptEncryption {
        report("- usesNonExemptEncryption: `\(value)` (set at upload)")
        return
    }
    let body = try JSONSerialization.data(withJSONObject: [
        "data": ["type": "builds", "id": build.id, "attributes": ["usesNonExemptEncryption": false]],
    ])
    let (status, data) = try await client.send("PATCH", "/v1/builds/\(build.id)", body: body)
    guard status == 200 else {
        throw ScriptError.http(method: "PATCH", path: "/v1/builds/\(build.id)", status: status, body: bodyText(data))
    }
    report("- usesNonExemptEncryption: was unset, set to `false`")
}

func findGroup(_ client: ASCClient, _ config: Config) async throws -> Resource<BetaGroupAttributes> {
    let list = try await client.get(ResourceList<BetaGroupAttributes>.self, "/v1/betaGroups", query: [
        ("filter[app]", config.appID),
        ("filter[name]", config.groupName),
        ("filter[isInternalGroup]", "true"),
        ("fields[betaGroups]", "name,isInternalGroup,hasAccessToAllBuilds"),
    ])
    guard let group = list.data.first(where: { $0.attributes?.name == config.groupName }) else {
        let names = list.data.compactMap { $0.attributes?.name }.joined(separator: ", ")
        throw ScriptError.failed("No internal beta group named \"\(config.groupName)\" (found: \(names.isEmpty ? "none" : names)).")
    }
    return group
}

func isBuildInGroup(_ client: ASCClient, _ config: Config, buildID: String, groupID: String) async throws -> Bool {
    let list = try await client.get(ResourceList<BuildAttributes>.self, "/v1/builds", query: [
        ("filter[app]", config.appID),
        ("filter[id]", buildID),
        ("filter[betaGroups]", groupID),
        ("fields[builds]", "version"),
    ])
    return list.data.contains { $0.id == buildID }
}

/// Posts the build to the group, from the build's side and then from the
/// group's side. Returns the errors, or an empty list after an HTTP 204.
func postBuildToGroup(_ client: ASCClient, buildID: String, groupID: String) async throws -> [String] {
    let groupBody = try JSONSerialization.data(withJSONObject: ["data": [["type": "betaGroups", "id": groupID]]])
    let path = "/v1/builds/\(buildID)/relationships/betaGroups"
    let (status, data) = try await client.send("POST", path, body: groupBody)
    if status == 204 {
        print("POST \(path): HTTP 204.")
        return []
    }
    var errors = ["POST \(path) returned HTTP \(status): \(bodyText(data))"]
    print(errors[0])
    let buildBody = try JSONSerialization.data(withJSONObject: ["data": [["type": "builds", "id": buildID]]])
    let groupPath = "/v1/betaGroups/\(groupID)/relationships/builds"
    let (groupStatus, groupData) = try await client.send("POST", groupPath, body: buildBody)
    if groupStatus == 204 {
        print("POST \(groupPath): HTTP 204.")
        return []
    }
    errors.append("POST \(groupPath) returned HTTP \(groupStatus): \(bodyText(groupData))")
    print(errors[1])
    return errors
}

/// Gives the build to the group's testers. The step passes when the add
/// returns HTTP 204, when a read back shows the build in the group, or when
/// the build's internalBuildState is IN_BETA_TESTING. A refusal (for example
/// a 404 just after processing) is tried again until the add timeout.
func addBuild(_ client: ASCClient, _ config: Config, buildID: String, groupID: String) async throws {
    let deadline = Date().addingTimeInterval(config.addTimeout)
    var lastState = ""
    while true {
        let detail = await buildBetaDetail(client, buildID: buildID)
        if detail != lastState {
            print("buildBetaDetail: \(detail)")
            lastState = detail
        }
        if try await isBuildInGroup(client, config, buildID: buildID, groupID: groupID) {
            report("- Group: the build is in \"\(config.groupName)\" (`\(groupID)`)")
            report("- buildBetaDetail: \(detail)")
            return
        }
        if detail.contains("internalBuildState `IN_BETA_TESTING`") {
            report("- Group: internalBuildState is `IN_BETA_TESTING`; the build is not linked to \"\(config.groupName)\" in the API")
            report("- buildBetaDetail: \(detail)")
            return
        }
        let errors = try await postBuildToGroup(client, buildID: buildID, groupID: groupID)
        if errors.isEmpty {
            report("- Group: added to \"\(config.groupName)\" (`\(groupID)`), HTTP 204")
            await report("- buildBetaDetail: \(buildBetaDetail(client, buildID: buildID))")
            return
        }
        if Date() > deadline {
            report("- buildBetaDetail: \(detail)")
            throw ScriptError.failed(
                "The build is not in \"\(config.groupName)\" after \(Int(config.addTimeout)) s. " + errors.joined(separator: " | ")
            )
        }
        try await Task.sleep(nanoseconds: UInt64(config.interval * 1_000_000_000))
    }
}

/// The build's TestFlight state on one line, for the log.
func buildBetaDetail(_ client: ASCClient, buildID: String) async -> String {
    do {
        let detail = try await client.get(
            ResourceOne<BuildBetaDetailAttributes>.self,
            "/v1/builds/\(buildID)/buildBetaDetail",
            query: [("fields[buildBetaDetails]", "internalBuildState,autoNotifyEnabled")]
        )
        let state = detail.data.attributes?.internalBuildState ?? "unknown"
        let notify = detail.data.attributes?.autoNotifyEnabled.map(String.init) ?? "unknown"
        return "internalBuildState `\(state)`, autoNotifyEnabled `\(notify)`"
    } catch {
        return "not read (\(error))"
    }
}

func run() async throws {
    let config = try Config.fromEnvironment()
    let client = try ASCClient(tokens: TokenMaker(keyID: config.keyID, issuerID: config.issuerID, key: loadKey(path: config.keyPath)))
    report("### TestFlight internal group (MATRIX-281)")
    report("- Build number: `\(config.buildNumber)` (version \(config.marketingVersion))")
    let build = try await waitForBuild(client, config)
    report("- Build id: `\(build.id)`, processingState: `\(build.attributes?.processingState ?? "unknown")`")
    try await applyExportCompliance(client, build)
    let group = try await findGroup(client, config)
    let access = group.attributes?.hasAccessToAllBuilds.map(String.init) ?? "unknown"
    report("- Group \"\(config.groupName)\" (`\(group.id)`): hasAccessToAllBuilds `\(access)`")
    try await addBuild(client, config, buildID: build.id, groupID: group.id)
}

// MARK: - Self-test

/// Makes a token offline and checks its header, claims, and signature.
func selfTest(keyPath: String?) throws {
    let key: P256.Signing.PrivateKey = if let keyPath {
        try loadKey(path: keyPath)
    } else {
        try P256.Signing.PrivateKey(pemRepresentation: P256.Signing.PrivateKey().pemRepresentation)
    }
    let now = Date()
    let token = try TokenMaker(keyID: "TESTKEY123", issuerID: "00000000-0000-0000-0000-000000000000", key: key).make(now: now)
    let parts = token.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3,
          let headerData = base64URLDecode(parts[0]),
          let claimsData = base64URLDecode(parts[1]),
          let signatureData = base64URLDecode(parts[2])
    else {
        throw ScriptError.failed("The token does not have three base64url parts.")
    }
    let header = try JSONDecoder().decode(JWTHeader.self, from: headerData)
    let claims = try JSONDecoder().decode(JWTClaims.self, from: claimsData)
    print("header: \(String(bytes: headerData, encoding: .utf8) ?? "")")
    print("claims: \(String(bytes: claimsData, encoding: .utf8) ?? "")")
    print("signature: \(signatureData.count) bytes")
    let signature = try P256.Signing.ECDSASignature(rawRepresentation: signatureData)
    let signingInput = Data("\(parts[0]).\(parts[1])".utf8)
    let checks: [(String, Bool)] = [
        ("alg is ES256", header.alg == "ES256"),
        ("kid is the key id", header.kid == "TESTKEY123"),
        ("typ is JWT", header.typ == "JWT"),
        ("aud is appstoreconnect-v1", claims.aud == "appstoreconnect-v1"),
        ("iat is now", abs(claims.iat - Int(now.timeIntervalSince1970)) <= 1),
        ("exp is at most 20 minutes after iat", claims.exp > claims.iat && claims.exp - claims.iat <= 1200),
        ("signature is 64 bytes", signatureData.count == 64),
        ("signature verifies", key.publicKey.isValidSignature(signature, for: signingInput)),
    ]
    for (name, passed) in checks {
        print("\(passed ? "PASS" : "FAIL"): \(name)")
    }
    guard checks.allSatisfy(\.1) else { throw ScriptError.failed("Self-test failed.") }
    print("Self-test passed.")
}

// MARK: - Main

let arguments = CommandLine.arguments.dropFirst()
if arguments.first == "--self-test" {
    do {
        try selfTest(keyPath: arguments.dropFirst().first)
    } catch {
        print("error: \(error)")
        exit(1)
    }
    exit(0)
}

do {
    try await run()
    writeSummary()
} catch {
    report("- **Failed:** \(error)")
    report("- The upload to App Store Connect already happened. Only the group step failed: add the build to the group by hand.")
    print("::error title=TestFlight group::\(error)")
    writeSummary()
    exit(1)
}
