// testflight-notes.swift (MATRIX-337)
//
// Makes the "What to Test" text of a TestFlight build and writes it to
// NOTES_PATH. ci/asc-set-whats-new.swift puts it on the build after the
// upload. The range starts at the head commit of the newest successful run of
// this workflow (GitHub REST API) that is not this run and is this run's
// commit or an ancestor of it. With no such run: the last 20 commits.
//
// The text has only the build number, short SHAs, and commit subjects: a
// header line, then one line per story, "MATRIX-NNN: " and the start of the
// subject of the story's first commit. Merge commits are not listed. Stories
// that change only docs/, infra/, .github/, or ci/ are counted on one last
// line, unless all are of that kind. At most 4000 UTF-16 code units.
//
// Environment: GITHUB_SHA, GITHUB_RUN_ID, GITHUB_REPOSITORY, GITHUB_TOKEN,
// GITHUB_WORKFLOW_REF, BUILD_NUMBER, NOTES_PATH. Optional: GITHUB_API_URL,
// GITHUB_STEP_SUMMARY, NOTES_FROM (a start commit, in place of the API). An
// error gives a warning in the step summary and exit status 0.
//
// Usage:
//   swiftc -O -o notes ci/testflight-notes.swift && ./notes
//   ./notes --self-test   (offline checks of the text builder)

import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

/// TestFlight's limit for "What to Test" (UTF-16 code units, to be safe).
let notesLimit = 4000
/// The number of commits when no earlier TestFlight build is found.
let fallbackCount = 20
/// The summary of a story line is cut at a word near this length.
let summaryLength = 150
/// Build number = run number + this offset (step "Compute build number" of testflight.yml).
let buildNumberOffset = 100
/// A commit that changes only files under these folders is not listed.
let unlistedFolders = ["docs/", "infra/", ".github/", "ci/"]

struct NotesError: Error, CustomStringConvertible {
    let description: String
}

// MARK: - Commits

struct Commit: Equatable {
    let sha: String
    let parents: [String]
    let subject: String
    let files: [String]

    /// True when the commit changes files and all of them are in unlisted folders.
    var isUnlisted: Bool {
        !files.isEmpty && files.allSatisfy { file in unlistedFolders.contains { file.hasPrefix($0) } }
    }
}

/// The record separator 1E and the field separator 1F of `gitLogFormat`.
let (recordSeparator, fieldSeparator): (Character, Character) = ("\u{1E}", "\u{1F}")
let gitLogFormat = "--format=%x1E%H%x1F%P%x1F%s"

/// Reads `git log --name-only --no-renames` output in `gitLogFormat`.
func parseGitLog(_ output: String) -> [Commit] {
    output.split(separator: recordSeparator).compactMap { record in
        let lines = record.split(separator: "\n", omittingEmptySubsequences: false)
        guard let header = lines.first else { return nil }
        let fields = header.split(separator: fieldSeparator, omittingEmptySubsequences: false)
        guard fields.count >= 3, !fields[0].isEmpty else { return nil }
        let files = lines.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return Commit(
            sha: String(fields[0]),
            parents: fields[1].split(separator: " ").map(String.init),
            subject: fields[2...].joined(separator: String(fieldSeparator)),
            files: files
        )
    }
}

// MARK: - Subjects

/// For example stories "MATRIX-316, MATRIX-317" (nil for other commits), qualifier "review fixes",
/// and the text after the colon.
struct Subject: Equatable {
    let stories: String?
    let qualifier: String
    let text: String
}

/// "MATRIX-NNN[, MATRIX-NNN] [qualifier]: text", with at most 40 characters of qualifier.
let storyPattern = try? NSRegularExpression(pattern: #"^(MATRIX-\d+(?:(?:\s*[,&]\s*|\s+and\s+)MATRIX-\d+)*)([^:]{0,40}):\s*(.*)$"#)

func parseSubject(_ subject: String) -> Subject {
    let trimmed = subject.trimmingCharacters(in: .whitespaces)
    guard let match = storyPattern?.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
          let ids = Range(match.range(at: 1), in: trimmed), let qualifier = Range(match.range(at: 2), in: trimmed),
          let text = Range(match.range(at: 3), in: trimmed)
    else {
        return Subject(stories: nil, qualifier: "", text: trimmed)
    }
    let stories = trimmed[ids].split { !($0.isLetter || $0.isNumber || $0 == "-") }.filter { $0.hasPrefix("MATRIX-") }
    return Subject(
        stories: stories.joined(separator: ", "),
        qualifier: trimmed[qualifier].trimmingCharacters(in: CharacterSet(charactersIn: " ,")),
        text: String(trimmed[text])
    )
}

/// The first clause of a subject text: up to the first ": " when that gives
/// 20 to 180 characters, else cut at a word near `length`. "…" marks a cut.
func summarize(_ text: String, length: Int = summaryLength) -> String {
    var clause = Substring(text)
    var cut = false
    if let colon = text.range(of: ": ") {
        let head = text[..<colon.lowerBound]
        if head.count >= 20, head.count <= length + 30 {
            clause = head
            cut = true
        }
    }
    if clause.count > length + 30 {
        let start = clause.prefix(length)
        if let space = start.lastIndex(of: " "), start.distance(from: start.startIndex, to: space) >= length / 2 {
            clause = start[..<space]
        } else {
            clause = start
        }
        cut = true
    }
    if cut {
        while let last = clause.last, " ,;:-".contains(last) {
            clause = clause.dropLast()
        }
        return clause + "…"
    }
    return String(clause)
}

// MARK: - Notes

/// The previous TestFlight build: its build number and its head commit.
struct PreviousBuild: Equatable {
    let buildNumber: String
    let sha: String
}

typealias StoryLine = (text: String, isUnlisted: Bool)

/// One line per story (newest story first) or per commit without a story.
/// The line of a story has the summary of its oldest commit without a
/// qualifier, else of its oldest commit, and the number of other commits.
func storyLines(_ commits: [Commit]) -> [StoryLine] {
    var order: [String] = []
    var groups: [String: [(Commit, Subject)]] = [:]
    for commit in commits where commit.parents.count <= 1 {
        let subject = parseSubject(commit.subject)
        let key = subject.stories ?? "commit " + commit.sha
        if groups[key] == nil { order.append(key) }
        groups[key, default: []].append((commit, subject))
    }
    return order.compactMap { key in
        guard let group = groups[key], let oldest = group.last else { return nil }
        let (_, subject) = group.last { $0.1.qualifier.isEmpty } ?? oldest
        let summary = summarize(subject.text)
        let others = group.count - 1
        let count = others == 0 ? "" : others == 1 ? " (+1 fix)" : " (+\(others) fixes)"
        let label = subject.stories.map { subject.qualifier.isEmpty ? $0 + ": " : $0 + " " + subject.qualifier + ": " } ?? ""
        return (text: label + summary + count, isUnlisted: group.allSatisfy(\.0.isUnlisted))
    }
}

func shortSHA(_ sha: String) -> String {
    String(sha.prefix(7))
}

/// The complete text, at most `limit` UTF-16 code units.
func notesText(buildNumber: String, head: String, previous: PreviousBuild?, commits: [Commit], limit: Int = notesLimit) -> String {
    let header = if let previous {
        "Build \(buildNumber) (\(shortSHA(head))). Changes since build \(previous.buildNumber) (\(shortSHA(previous.sha))):"
    } else {
        "Build \(buildNumber) (\(shortSHA(head))). The last \(fallbackCount) commits (no earlier TestFlight build found):"
    }
    let all = storyLines(commits)
    if all.isEmpty, let previous {
        // For example a new run at the commit of the previous build.
        return "Build \(buildNumber) (\(shortSHA(head))). No changes since build \(previous.buildNumber) (\(shortSHA(previous.sha)))."
    }
    let listed = all.filter { !$0.isUnlisted }
    let lines: [String]
    var also: [String] = []
    if all.isEmpty {
        lines = ["No changes."]
    } else if listed.isEmpty {
        lines = all.map(\.text)
    } else {
        lines = listed.map(\.text)
        let unlisted = all.count - listed.count
        if unlisted > 0 {
            also = ["Also \(unlisted) CI or docs \(unlisted == 1 ? "change" : "changes")."]
        }
    }
    var text = ([header] + lines + also).joined(separator: "\n")
    if text.utf16.count <= limit { return text }
    // Too long: keep the first lines that fit with the "… and N more" line.
    var kept = lines
    while !kept.isEmpty {
        kept.removeLast()
        text = ([header] + kept + ["… and \(lines.count - kept.count) more"] + also).joined(separator: "\n")
        if text.utf16.count <= limit { return text }
    }
    // Only when the limit is smaller than the header (ASCII), as in the self-test.
    return String(header.prefix(limit))
}

// MARK: - Previous run

struct WorkflowRuns: Decodable {
    let workflowRuns: [WorkflowRun]
}

/// A run of the GitHub REST API (decoded with convertFromSnakeCase).
struct WorkflowRun: Decodable, Equatable {
    let id: Int
    let runNumber: Int
    let runAttempt: Int
    let headSha: String

    var buildNumber: String {
        "\(runNumber + buildNumberOffset).\(runAttempt)"
    }
}

func decodeRuns(_ data: Data) throws -> [WorkflowRun] {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(WorkflowRuns.self, from: data).workflowRuns
}

/// The newest run (by run number) that is not this run and whose commit is
/// this commit or an ancestor of it.
func previousRun(_ runs: [WorkflowRun], currentRunID: Int?, head: String, isAncestor: (String) -> Bool) -> WorkflowRun? {
    runs.sorted { $0.runNumber > $1.runNumber }.first { run in
        run.id != currentRunID && (run.headSha == head || isAncestor(run.headSha))
    }
}

/// The successful runs of this workflow (one page of 50).
func successfulRuns(environment env: [String: String]) async throws -> [WorkflowRun] {
    guard let repository = env["GITHUB_REPOSITORY"], !repository.isEmpty,
          let token = env["GITHUB_TOKEN"], !token.isEmpty
    else {
        throw NotesError(description: "GITHUB_REPOSITORY or GITHUB_TOKEN is not set.")
    }
    let api = env["GITHUB_API_URL"].flatMap { $0.isEmpty ? nil : $0 } ?? "https://api.github.com"
    let workflow = workflowFile(env["GITHUB_WORKFLOW_REF"] ?? "") ?? "testflight.yml"
    var components = URLComponents(string: "\(api)/repos/\(repository)/actions/workflows/\(workflow)/runs")
    components?.queryItems = [URLQueryItem(name: "status", value: "success"), URLQueryItem(name: "per_page", value: "50")]
    guard let url = components?.url else { throw NotesError(description: "Bad URL for the workflow runs.") }
    var request = URLRequest(url: url)
    request.timeoutInterval = 30
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    // At most 60 s in all, so that a slow API cannot hold the step.
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource = 60
    let (data, response) = try await URLSession(configuration: configuration).data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else { throw NotesError(description: "GET \(url.path) returned HTTP \(status).") }
    return try decodeRuns(data)
}

/// "owner/repo/.github/workflows/testflight.yml@refs/heads/main" gives "testflight.yml".
func workflowFile(_ ref: String) -> String? {
    guard let start = ref.range(of: ".github/workflows/") else { return nil }
    let file = ref[start.upperBound...].prefix { $0 != "@" }
    return file.isEmpty ? nil : String(file)
}

// MARK: - Git

/// Runs git with arguments (no shell). Returns the status and stdout.
func git(_ arguments: [String]) throws -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git"] + arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(bytes: data, encoding: .utf8) ?? "")
}

func isAncestor(_ sha: String, of head: String) -> Bool {
    (try? git(["merge-base", "--is-ancestor", sha, head]).status) == 0
}

/// The commits of the range, newest first. With no start, the last 20 commits.
func commits(from start: String?, to head: String) throws -> [Commit] {
    let range = start.map { ["\($0)..\(head)"] } ?? ["-n", "\(fallbackCount)", head]
    let result = try git(["log", gitLogFormat, "--name-only", "--no-renames"] + range + ["--"])
    guard result.status == 0 else {
        throw NotesError(description: "git log \(range.joined(separator: " ")) exited with status \(result.status).")
    }
    return parseGitLog(result.output)
}

func writeSummary(_ lines: [String]) {
    guard let path = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"], !path.isEmpty,
          let handle = FileHandle(forWritingAtPath: path) else { return }
    handle.seekToEndOfFile()
    handle.write(Data(("\n" + lines.joined(separator: "\n") + "\n").utf8))
    handle.closeFile()
}

/// The text in a fence that no line of the text can close.
func fenced(_ text: String) -> [String] {
    var fence = "```"
    while text.contains(fence) {
        fence += "`"
    }
    return [fence + "text", text, fence]
}

// MARK: - Run

/// NOTES_FROM (a commit) takes the place of the API, for a local check.
func run() async throws {
    let env = ProcessInfo.processInfo.environment
    func value(_ name: String) throws -> String {
        guard let value = env[name], !value.isEmpty else { throw NotesError(description: "\(name) is not set.") }
        return value
    }
    let (head, notesPath) = try (value("GITHUB_SHA"), value("NOTES_PATH"))
    var summary = ["### TestFlight notes (MATRIX-337)"]
    var previous: PreviousBuild?
    let fallback = "the notes have the last \(fallbackCount) commits"
    if let from = env["NOTES_FROM"], !from.isEmpty {
        previous = PreviousBuild(buildNumber: "(local)", sha: from)
    } else {
        do {
            let current = env["GITHUB_RUN_ID"].flatMap(Int.init)
            let runs = try await successfulRuns(environment: env)
            if let run = previousRun(runs, currentRunID: current, head: head, isAncestor: { isAncestor($0, of: head) }) {
                previous = PreviousBuild(buildNumber: run.buildNumber, sha: run.headSha)
                summary.append("- Previous TestFlight build: \(run.buildNumber), run \(run.id), commit `\(shortSHA(run.headSha))`")
            } else {
                summary.append("- No earlier successful TestFlight run is an ancestor of this commit: \(fallback).")
            }
        } catch {
            summary.append("- **Warning:** the previous TestFlight run was not found (\(error)), so \(fallback).")
            print("::warning title=TestFlight notes::The previous TestFlight run was not found: \(error)")
        }
    }
    let range = try commits(from: previous?.sha, to: head)
    let text = try notesText(buildNumber: value("BUILD_NUMBER"), head: head, previous: previous, commits: range)
    try Data(text.utf8).write(to: URL(fileURLWithPath: notesPath))
    summary.append("- What to Test (\(text.utf16.count) of \(notesLimit) characters):")
    summary.append(contentsOf: fenced(text))
    writeSummary(summary)
}

// MARK: - Self-test

typealias Check = (name: String, passed: Bool)

func subjectChecks() -> [Check] {
    let long = "Round uses its own build of matrix-rust-sdk 26.11.11 with the MATRIX-328 patch, so a chat no longer stays unread: "
        + "the local package takes the place"
    let wordCut = summarize(Array(repeating: "word", count: 60).joined(separator: " "))
    let log = "\u{1E}aaaa111\u{1F}bbbb222\u{1F}MATRIX-2: b\n\nApp/A.swift\nci/x.swift\n"
        + "\u{1E}cccc333\u{1F}dddd444 eeee555\u{1F}Merge branch 'x'\n"
        + "\u{1E}ffff666\u{1F}\u{1F}first\n\ndocs/a.md\n"
    let parsed = parseGitLog(log)
    return [
        ("plain story", parseSubject("MATRIX-300: TestFlight builds use Xcode")
            == Subject(stories: "MATRIX-300", qualifier: "", text: "TestFlight builds use Xcode")),
        ("qualifier", parseSubject("MATRIX-336 review fixes: the rule's doc says")
            == Subject(stories: "MATRIX-336", qualifier: "review fixes", text: "the rule's doc says")),
        ("two stories", parseSubject("MATRIX-316, MATRIX-317: the unread number")
            == Subject(stories: "MATRIX-316, MATRIX-317", qualifier: "", text: "the unread number")),
        ("no story", parseSubject("Docs: CLAUDE.md records").stories == nil),
        ("story without colon", parseSubject("MATRIX-12 fix the build").stories == nil),
        ("cut at the first colon", summarize(long) == long.components(separatedBy: ": ")[0] + "…"),
        ("short text as is", summarize("TestFlight builds use Xcode 27.2") == "TestFlight builds use Xcode 27.2"),
        ("short colon clause is not a cut", summarize("Docs: CLAUDE.md records the flow") == "Docs: CLAUDE.md records the flow"),
        ("word cut near 150", wordCut.hasSuffix("word…") && (summaryLength - 10 ... summaryLength + 1).contains(wordCut.count)),
        ("hard cut without spaces", summarize(String(repeating: "x", count: 400)) == String(repeating: "x", count: summaryLength) + "…"),
        ("git log records and files", parsed.count == 3 && parsed[0].files == ["App/A.swift", "ci/x.swift"]),
        ("git log merge", parsed.count == 3 && parsed[1].parents.count == 2 && parsed[0].parents.count == 1),
        ("git log root commit", parsed.last?.parents == [] && parsed.last?.isUnlisted == true),
    ]
}

func notesChecks() -> [Check] {
    // Newest first, as git log gives them.
    let app = ["MactrixiOS/View.swift"]
    let commits = [
        Commit(sha: "9000000a", parents: ["8"], subject: "MATRIX-336 recheck fix: the fake's two room guards", files: app),
        Commit(sha: "8000000a", parents: ["7"], subject: "MATRIX-336 review fixes: the rule's doc says", files: app),
        Commit(sha: "7000000a", parents: ["6"], subject: "MATRIX-336: a test rule for the timelines", files: app),
        Commit(sha: "6000000a", parents: ["5", "x"], subject: "Merge branch 'main'", files: []),
        Commit(sha: "5000000a", parents: ["4"], subject: "MATRIX-335 review fixes: the release steps say", files: app),
        Commit(sha: "4000000a", parents: ["3"], subject: "MATRIX-302: the CI uses Xcode 27.2", files: [".github/x.yml", "ci/a.swift"]),
        Commit(sha: "3000000a", parents: ["2"], subject: "STATUS.md: snapshot of 2026-11-30", files: ["docs/STATUS.md"]),
        Commit(sha: "2000000a", parents: ["1"], subject: "Snapshot stubs: fixed sRGB colors", files: app),
    ]
    let previous = PreviousBuild(buildNumber: "170.5", sha: "62f34bde82cd")
    func notes(_ commits: [Commit], previous: PreviousBuild? = previous, limit: Int = notesLimit) -> String {
        notesText(buildNumber: "171.1", head: "9000000aaaaa", previous: previous, commits: commits, limit: limit)
    }
    let many = (1 ... 400).map { number in
        Commit(sha: "\(number)", parents: ["p"], subject: "MATRIX-\(number): " + String(repeating: "é😀 ", count: 30), files: app)
    }
    let limited = notes(many).split(separator: "\n")
    // The header and the "… and N more" line are not story lines.
    let shown = limited.count - 2
    return [
        ("one line per story, merges skipped", storyLines(commits).map(\.text) == [
            "MATRIX-336: a test rule for the timelines (+2 fixes)",
            "MATRIX-335 review fixes: the release steps say",
            "MATRIX-302: the CI uses Xcode 27.2",
            "STATUS.md: snapshot of 2026-11-30",
            "Snapshot stubs: fixed sRGB colors",
        ]),
        ("text with unlisted changes", notes(commits) == """
        Build 171.1 (9000000). Changes since build 170.5 (62f34bd):
        MATRIX-336: a test rule for the timelines (+2 fixes)
        MATRIX-335 review fixes: the release steps say
        Snapshot stubs: fixed sRGB colors
        Also 2 CI or docs changes.
        """),
        ("only CI changes are listed", notes([commits[5]]).hasSuffix("\nMATRIX-302: the CI uses Xcode 27.2")),
        ("fallback header", notes([commits[2]], previous: nil).hasPrefix("Build 171.1 (9000000). The last 20 commits")),
        ("empty range", notes([]) == "Build 171.1 (9000000). No changes since build 170.5 (62f34bd)."),
        ("merges only", notes([commits[3]]) == notes([])),
        ("empty range, no previous build", notes([], previous: nil).hasSuffix("found):\nNo changes.")),
        ("limit is 4000", notes(many).utf16.count <= notesLimit && notes(many).utf16.count > notesLimit - 200),
        ("… and N more", limited.last.map(String.init) == "… and \(400 - shown) more"),
        ("small limit", notes(many, limit: 40).utf16.count <= 40),
    ]
}

func runChecks() throws -> [Check] {
    let runs = [
        WorkflowRun(id: 3, runNumber: 70, runAttempt: 5, headSha: "head"),
        WorkflowRun(id: 9, runNumber: 72, runAttempt: 1, headSha: "other-branch"),
        WorkflowRun(id: 2, runNumber: 68, runAttempt: 3, headSha: "old"),
        WorkflowRun(id: 4, runNumber: 71, runAttempt: 1, headSha: "current"),
    ]
    let ancestors: Set = ["head", "old", "older"]
    let picked = previousRun(runs, currentRunID: 4, head: "new") { ancestors.contains($0) }
    let sameCommit = previousRun(runs, currentRunID: 4, head: "head") { _ in false }
    let json = #"{"total_count":1,"workflow_runs":[{"id":52797395612,"run_number":70,"run_attempt":5,"head_sha":"62f34bde"}]}"#
    let decoded = WorkflowRun(id: 52_797_395_612, runNumber: 70, runAttempt: 5, headSha: "62f34bde")
    return try [
        ("previous run skips this run and other branches", picked?.id == 3 && picked?.buildNumber == "170.5"),
        ("previous run at this commit", sameCommit?.id == 3),
        ("no previous run", previousRun(Array(runs[1...]), currentRunID: 4, head: "x") { _ in false } == nil),
        ("decode workflow runs", decodeRuns(Data(json.utf8)) == [decoded]),
        ("workflow file", workflowFile("o/r/.github/workflows/testflight.yml@refs/heads/main") == "testflight.yml"),
        ("fence", fenced("a ``` b").first == "````text"),
    ]
}

func selfTest() throws {
    let checks = try subjectChecks() + notesChecks() + runChecks()
    for check in checks {
        print("\(check.passed ? "PASS" : "FAIL"): \(check.name)")
    }
    guard checks.allSatisfy(\.passed) else { throw NotesError(description: "Self-test failed.") }
    print("Self-test passed (\(checks.count) checks).")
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
    print("::warning title=TestFlight notes::The notes were not made: \(error)")
    writeSummary([
        "### TestFlight notes (MATRIX-337)",
        "- **Warning:** the notes were not made (\(error)). The build gets no What to Test text.",
    ])
}

exit(0)
