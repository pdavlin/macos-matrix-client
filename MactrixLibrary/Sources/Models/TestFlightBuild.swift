import Foundation

/// The number of a build that the TestFlight workflow made (MATRIX-320):
/// `run_number + 100`, a dot, and `run_attempt`
/// (`.github/workflows/testflight.yml`).
///
/// No other build has this form: `CURRENT_PROJECT_VERSION` of the project is
/// 1.
public struct TestFlightBuild: Comparable, Codable, Sendable {
    /// The offset of the workflow, from the time before it existed.
    static let offset = 100

    public let run: Int
    public let attempt: Int

    public init(run: Int, attempt: Int) {
        self.run = run
        self.attempt = attempt
    }

    /// Nil for a text that is not two numbers with one dot.
    public init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.allSatisfy { ("0" ... "9").contains($0) } }),
              let run = Int(parts[0]), let attempt = Int(parts[1])
        else { return nil }
        self.init(run: run, attempt: attempt)
    }

    /// The text of `CFBundleVersion`, and of TestFlight.
    public var text: String {
        "\(run).\(attempt)"
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.run, lhs.attempt) < (rhs.run, rhs.attempt)
    }
}

/// The question to GitHub: which run of the TestFlight workflow on main was
/// the newest good one (MATRIX-320).
///
/// iOS has no API for this, and the App Store Connect API needs a private
/// key. The repo is public, so GitHub answers with no key. A run is good only
/// after its build is in the TestFlight group.
public enum TestFlightRuns {
    fileprivate static let branch = "main"
    fileprivate static let workflow = ".github/workflows/testflight.yml"

    /// The request has nothing about the user, the account, or the device.
    /// `URLSession` would add the version of the app and of iOS
    /// (`User-Agent`) and the languages of the user (`Accept-Language`), so
    /// both are set here.
    public static var request: URLRequest? {
        guard let url = URL(
            string: "https://api.github.com/repos/pdavlin/macos-matrix-client/actions/workflows/testflight.yml/runs"
                + "?branch=\(branch)&status=success&per_page=1"
        ) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Round", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        return request
    }

    /// The newest build of an answer, or nil: no good run, or an answer that
    /// is not the list of runs. A repo that is private or gone gives 404.
    public static func newestBuild(in data: Data, status: Int) -> TestFlightBuild? {
        guard status == 200 else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let runs = (try? decoder.decode(TestFlightRunList.self, from: data))?.workflowRuns ?? []
        return runs.filter(\.isGood)
            .map { TestFlightBuild(run: $0.runNumber + TestFlightBuild.offset, attempt: $0.runAttempt) }
            .max()
    }
}

/// The part of GitHub's answer that the app reads.
private struct TestFlightRunList: Decodable {
    struct Run: Decodable {
        let path: String
        let headBranch: String?
        let conclusion: String?
        let runNumber: Int
        let runAttempt: Int

        /// GitHub filters the runs. This is for a filter that it ignores one
        /// day: a run that still works has no build yet.
        var isGood: Bool {
            conclusion == "success" && headBranch == TestFlightRuns.branch && path == TestFlightRuns.workflow
        }
    }

    let workflowRuns: [Run]
}
