// asc-revoke-run-certificate.swift (MATRIX-289)
//
// Revokes the Apple Development certificate that this TestFlight run made.
//
// The archive step uses automatic signing with the App Store Connect API key
// and -allowProvisioningUpdates. A GitHub-hosted runner starts with an empty
// keychain, so Xcode makes a new Apple Development certificate ("Created via
// API") each run. Its private key exists only on the runner, and the account
// reaches its certificate limit after about a dozen runs.
//
// The tool revokes a certificate only when both of these are true:
// - its identity (certificate and private key) is in this runner's keychain,
//   and its name starts with "Apple Development:";
// - the App Store Connect certificate has the same serial and byte for byte
//   the same content as the local certificate.
// It never revokes a certificate that this runner did not make.
//
// Environment: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (the .p8 file), and
// ARCHIVE_OUTCOME (the outcome of the archive step). When the archive step
// succeeded, a keychain with no such identity is an error: the certificate
// exists, and the tool did not find it. After a failed, cancelled, or skipped
// archive there can be no certificate, so that is not an error.
// The result goes to stdout and to $GITHUB_STEP_SUMMARY. The tool never
// prints the key, a token, or a request header.
//
// Usage:
//   swiftc -O -o revoke ci/asc-revoke-run-certificate.swift && ./revoke

import CryptoKit
import Foundation
import Security

setvbuf(stdout, nil, _IOLBF, 0)

// MARK: - JWT

struct JWTHeader: Encodable {
    let alg: String
    let kid: String
    let typ: String
}

struct JWTClaims: Encodable {
    let iss: String
    let iat: Int
    let exp: Int
    let aud: String
}

func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// An ES256 token with a lifetime of 15 minutes (Apple accepts at most 20).
func makeToken(keyID: String, issuerID: String, key: P256.Signing.PrivateKey) throws -> String {
    let iat = Int(Date().timeIntervalSince1970)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let header = try encoder.encode(JWTHeader(alg: "ES256", kid: keyID, typ: "JWT"))
    let claims = try encoder.encode(JWTClaims(iss: issuerID, iat: iat, exp: iat + 15 * 60, aud: "appstoreconnect-v1"))
    let signingInput = base64URL(header) + "." + base64URL(claims)
    // The raw representation is r || s (64 bytes), the JOSE form of ES256.
    let signature = try key.signature(for: Data(signingInput.utf8)).rawRepresentation
    return signingInput + "." + base64URL(signature)
}

// MARK: - Errors and summary

enum ScriptError: Error, CustomStringConvertible {
    case missingEnvironment(String)
    case failed(String)

    var description: String {
        switch self {
        case let .missingEnvironment(name):
            "The environment variable \(name) is not set."
        case let .failed(message):
            message
        }
    }
}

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

/// An API error body on one line, for the log and the step summary.
func bodyText(_ data: Data) -> String {
    (String(bytes: data, encoding: .utf8) ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
}

// MARK: - Local certificates

struct LocalCertificate {
    let summary: String
    let der: Data
    let serial: Data
}

/// The Apple Development identities (certificate and private key) in the
/// keychain search list of this runner.
func localDevelopmentCertificates() throws -> [LocalCertificate] {
    let query: [String: Any] = [
        kSecClass as String: kSecClassIdentity,
        kSecReturnRef as String: true,
        kSecMatchLimit as String: kSecMatchLimitAll,
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound {
        return []
    }
    guard status == errSecSuccess, let identities = result as? [SecIdentity] else {
        throw ScriptError.failed("The keychain query for identities failed with OSStatus \(status).")
    }
    var certificates: [LocalCertificate] = []
    for identity in identities {
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else { continue }
        let summary = (SecCertificateCopySubjectSummary(certificate) as String?) ?? ""
        guard summary.hasPrefix("Apple Development:"),
              let serial = SecCertificateCopySerialNumberData(certificate, nil) as Data?
        else { continue }
        certificates.append(LocalCertificate(summary: summary, der: SecCertificateCopyData(certificate) as Data, serial: serial))
    }
    return certificates
}

/// The serial as upper-case hex, in the forms App Store Connect can use:
/// all bytes, without leading zero bytes, and without leading zero digits.
func serialForms(_ serial: Data) -> [String] {
    let full = serial.map { String(format: "%02X", $0) }.joined()
    let bytes = serial.drop { $0 == 0 }.map { String(format: "%02X", $0) }.joined()
    let digits = String(full.drop { $0 == "0" })
    var forms: [String] = []
    for form in [full, bytes, digits] where !form.isEmpty && !forms.contains(form) {
        forms.append(form)
    }
    return forms
}

// MARK: - App Store Connect

struct CertificateAttributes: Decodable {
    let certificateType: String?
    let serialNumber: String?
    let certificateContent: String?
}

struct CertificateResource: Decodable {
    let id: String
    let attributes: CertificateAttributes?
}

struct CertificateList: Decodable {
    let data: [CertificateResource]
}

struct Client {
    let token: String
    let base = "https://api.appstoreconnect.apple.com"

    /// Sends one request. Retries a 429, a 5xx, or a network error up to two times.
    func send(_ method: String, _ path: String, query: [(String, String)] = []) async throws -> (Int, Data) {
        var components = URLComponents(string: base + path)
        if !query.isEmpty {
            components?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        guard let url = components?.url else {
            throw ScriptError.failed("Bad URL for \(path).")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        var attempt = 0
        while true {
            attempt += 1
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

    /// The certificates with this serial number.
    func certificates(serial: String) async throws -> [CertificateResource] {
        let (status, data) = try await send("GET", "/v1/certificates", query: [
            ("filter[serialNumber]", serial),
            ("fields[certificates]", "certificateType,serialNumber,certificateContent"),
            ("limit", "20"),
        ])
        guard status == 200 else {
            throw ScriptError.failed("GET /v1/certificates returned HTTP \(status): \(bodyText(data))")
        }
        return try JSONDecoder().decode(CertificateList.self, from: data).data
    }
}

/// The App Store Connect certificate with the local serial and the same content.
func findRemoteCertificate(_ client: Client, _ local: LocalCertificate) async throws -> CertificateResource? {
    for form in serialForms(local.serial) {
        let match = try await client.certificates(serial: form).first { resource in
            guard let content = resource.attributes?.certificateContent,
                  let der = Data(base64Encoded: content, options: .ignoreUnknownCharacters) else { return false }
            return der == local.der
        }
        if let match {
            return match
        }
    }
    return nil
}

// MARK: - Main

func run() async throws {
    report("### Run signing certificate (MATRIX-289)")
    let env = ProcessInfo.processInfo.environment
    let locals = try localDevelopmentCertificates()
    if locals.isEmpty {
        if env["ARCHIVE_OUTCOME"] == "success" {
            throw ScriptError.failed("The archive succeeded, but the runner keychain has no Apple Development identity. Nothing revoked.")
        }
        report("- No Apple Development identity is in the runner keychain. Nothing to revoke.")
        return
    }
    func value(_ name: String) throws -> String {
        guard let value = env[name], !value.isEmpty else { throw ScriptError.missingEnvironment(name) }
        return value
    }
    let keyID = try value("ASC_KEY_ID")
    let issuerID = try value("ASC_ISSUER_ID")
    let pem = try String(contentsOfFile: value("ASC_KEY_PATH"), encoding: .utf8)
    let token = try makeToken(keyID: keyID, issuerID: issuerID, key: P256.Signing.PrivateKey(pemRepresentation: pem))
    if env["GITHUB_ACTIONS"] == "true" {
        print("::add-mask::\(token)")
    }
    let client = Client(token: token)
    var failures: [String] = []
    for local in locals {
        let serial = serialForms(local.serial).first ?? "none"
        print("Local identity: \(local.summary), serial \(serial)")
        guard let remote = try await findRemoteCertificate(client, local) else {
            failures.append("No App Store Connect certificate has the serial and content of \(local.summary) (serial \(serial)).")
            continue
        }
        let path = "/v1/certificates/\(remote.id)"
        let (status, data) = try await client.send("DELETE", path)
        if status == 204 {
            let type = remote.attributes?.certificateType ?? "unknown"
            report("- Revoked the `\(type)` certificate \(local.summary), serial `\(serial)` (`\(remote.id)`)")
        } else {
            failures.append("DELETE \(path) returned HTTP \(status): \(bodyText(data))")
        }
    }
    guard failures.isEmpty else {
        throw ScriptError.failed(failures.joined(separator: " | "))
    }
}

do {
    try await run()
    writeSummary()
} catch {
    report("- **Failed:** \(error)")
    report("- Revoke this run's Apple Development certificate by hand, or the account reaches its certificate limit.")
    print("::error title=Run signing certificate::\(error)")
    writeSummary()
    exit(1)
}
