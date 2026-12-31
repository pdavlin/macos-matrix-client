// testflight-notes.swift (MATRIX-337)
//
// Makes the "What to Test" text of a TestFlight build and writes it to
// NOTES_PATH. ci/asc-set-whats-new.swift puts it on the build after the
// upload. The range starts at the head commit of the newest successful run of
// this workflow (GitHub REST API) that is not this run and is this run's
// commit or an ancestor of it. With no such run: the last 20 commits.
//
// The text explains the changes that a tester can see. It comes from the
// "Tester-Note:" lines of the commit messages (CLAUDE.md has the rule):
//
//   Tester-Note: A Slack attachment now shows as a card below the message.
//
// - A note can continue on the next lines. It ends at an empty line or at the
//   next trailer. A commit can have more than one note.
// - A story shows all its notes, oldest first, and the newest story is first.
// - "Tester-Note: none" says that a tester cannot see the commit.
// - A story with no Tester-Note line shows the subject of its first commit
//   without the story number, unless it changes only docs/, infra/, .github/,
//   or ci/.
//
// The text has no build numbers, SHAs, or story numbers. The step summary has
// them. Merge commits are not read. At most 4000 UTF-16 code units.
//
// Environment: GITHUB_SHA, GITHUB_RUN_ID, GITHUB_REPOSITORY, GITHUB_TOKEN,
// GITHUB_WORKFLOW_REF, BUILD_NUMBER, NOTES_PATH. Optional: GITHUB_API_URL,
// GITHUB_STEP_SUMMARY, NOTES_FROM (a start commit, in place of the API). An
// error gives a warning in the step summary and exit status 0.
//
// Usage:
//   swiftc -O -o notes ci/testflight-notes.swift && ./notes
//   ./notes --self-test   (offline checks of the text builder)

// swiftlint:disable file_length
// One file, because the workflow compiles each tool from one source file.

import Foundation

setvbuf(stdout, nil, _IOLBF, 0)

/// TestFlight's limit for "What to Test" (UTF-16 code units, to be safe).
let notesLimit = 4000
/// The number of commits when no earlier TestFlight build is found.
let fallbackCount = 20
/// One note is cut at a word near this length.
let summaryLength = 1000
/// Build number = run number + this offset (step "Compute build number" of testflight.yml).
let buildNumberOffset = 100
/// A commit that changes only files under these folders is not listed, unless it has a note.
let unlistedFolders = ["docs/", "infra/", ".github/", "ci/"]

struct NotesError: Error, CustomStringConvertible {
    let description: String
}

// MARK: - Commits

struct Commit: Equatable {
    let sha: String
    let parents: [String]
    let subject: String
    var body = ""
    let files: [String]

    /// True when the commit changes files and all of them are in unlisted folders.
    var isUnlisted: Bool {
        !files.isEmpty && files.allSatisfy { file in unlistedFolders.contains { file.hasPrefix($0) } }
    }
}

/// The record separator 1E and the field separator 1F of `gitLogFormat`.
let (recordSeparator, fieldSeparator): (Character, Character) = ("\u{1E}", "\u{1F}")
let gitLogFormat = "--format=%x1E%H%x1F%P%x1F%s%x1F%b%x1F"

/// Reads `git log --name-only --no-renames` output in `gitLogFormat`. The body
/// has more than one line, so the fields are split before the lines.
func parseGitLog(_ output: String) -> [Commit] {
    output.split(separator: recordSeparator).compactMap { record in
        let fields = record.split(separator: fieldSeparator, omittingEmptySubsequences: false)
        guard fields.count >= 5, !fields[0].isEmpty, let files = fields.last else { return nil }
        return Commit(
            sha: String(fields[0]),
            parents: fields[1].split(separator: " ").map(String.init),
            subject: String(fields[2]),
            body: fields[3 ..< fields.count - 1].joined(separator: " "),
            files: files.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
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

/// The text as is, or cut at a word near `length`. "…" marks a cut.
func summarize(_ text: String, length: Int = summaryLength) -> String {
    guard text.count > length else { return text }
    var start = text.prefix(length)
    if let space = start.lastIndex(of: " "), start.distance(from: start.startIndex, to: space) >= length / 2 {
        start = start[..<space]
    }
    while let last = start.last, " ,;:-".contains(last) {
        start = start.dropLast()
    }
    return start + "…"
}

/// The text without story numbers, for example "the MATRIX-328 patch" gives "the patch".
func withoutStoryNumbers(_ text: String) -> String {
    let list = #"MATRIX-\d+(?:\s*[,&]\s*MATRIX-\d+)*"#
    return text
        .replacingOccurrences(of: #"\s*\("# + list + #"\)"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: list + #"\s*"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
}

// MARK: - Tester notes

let noteKey = "tester-note:"

/// The Tester-Note values of a commit body, each on one line. A value ends at
/// an empty line or at a line that starts as a trailer ("Co-Authored-By: ").
/// Empty when the body has no Tester-Note line.
func testerNotes(_ body: String) -> [String] {
    var notes: [[String]] = []
    var isInNote = false
    for line in body.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespaces) }) {
        if line.lowercased().hasPrefix(noteKey) {
            notes.append([line.dropFirst(noteKey.count).trimmingCharacters(in: .whitespaces)])
            isInNote = true
        } else if line.isEmpty || line.range(of: #"^[A-Za-z]+(-[A-Za-z]+)+: "#, options: .regularExpression) != nil {
            isInNote = false
        } else if isInNote {
            notes[notes.count - 1].append(line)
        }
    }
    return notes.map { $0.filter { !$0.isEmpty }.joined(separator: " ") }.filter { !$0.isEmpty }
}

/// True for the value "none": a tester cannot see the commit.
func isNone(_ note: String) -> Bool {
    ["none", "none."].contains(note.lowercased())
}

// MARK: - Notes

/// The previous TestFlight build: its build number and its head commit.
struct PreviousBuild: Equatable {
    let buildNumber: String
    let sha: String
}

/// The notes of a story, or of a commit without a story.
struct Story: Equatable {
    /// "MATRIX-NNN", else the short SHA. Only for the step summary.
    let name: String
    /// Empty when a tester can see nothing of the story.
    let notes: [String]
    /// True when `notes` is the subject, because no commit has a Tester-Note line.
    let isFallback: Bool
}

/// The stories, newest first. The fallback is the subject of the oldest commit
/// without a qualifier, else of the oldest commit.
func stories(_ commits: [Commit]) -> [Story] {
    var order: [String] = []
    var groups: [String: [(commit: Commit, subject: Subject)]] = [:]
    for commit in commits where commit.parents.count <= 1 {
        let subject = parseSubject(commit.subject)
        let key = subject.stories ?? shortSHA(commit.sha)
        if groups[key] == nil { order.append(key) }
        groups[key, default: []].append((commit, subject))
    }
    return order.compactMap { key in
        guard let group = groups[key], let oldest = group.last else { return nil }
        let written = group.reversed().flatMap { testerNotes($0.commit.body) }
        if !written.isEmpty {
            return Story(name: key, notes: written.filter { !isNone($0) }.map(noteLine), isFallback: false)
        }
        if group.allSatisfy(\.commit.isUnlisted) {
            return Story(name: key, notes: [], isFallback: false)
        }
        let subject = group.last { $0.subject.qualifier.isEmpty } ?? oldest
        return Story(name: key, notes: [noteLine(subject.subject.text)], isFallback: true)
    }
}

func noteLine(_ text: String) -> String {
    "- " + summarize(withoutStoryNumbers(text))
}

func shortSHA(_ sha: String) -> String {
    String(sha.prefix(7))
}

/// The complete text, at most `limit` UTF-16 code units and never empty.
func notesText(hasPrevious: Bool, commits: [Commit], limit: Int = notesLimit) -> String {
    let lines = stories(commits).flatMap(\.notes)
    if lines.isEmpty {
        return String("This build has no changes that you can see.".prefix(limit))
    }
    let header = hasPrevious ? "Changes since the previous build:" : "The latest changes:"
    var text = ([header] + lines).joined(separator: "\n")
    if text.utf16.count <= limit { return text }
    // Too long: keep the first notes that fit with the "… and N more" line.
    var kept = lines
    while !kept.isEmpty {
        kept.removeLast()
        text = ([header] + kept + ["… and \(lines.count - kept.count) more"]).joined(separator: "\n")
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
    let text = notesText(hasPrevious: previous != nil, commits: range)
    try Data(text.utf8).write(to: URL(fileURLWithPath: notesPath))
    try summary.append("- This build: \(value("BUILD_NUMBER")), commit `\(shortSHA(head))`")
    let fallbacks = stories(range).filter(\.isFallback).map(\.name)
    if !fallbacks.isEmpty {
        summary.append("- No Tester-Note line, so the notes have the commit subject: \(fallbacks.joined(separator: "; "))")
    }
    summary.append("- What to Test (\(text.utf16.count) of \(notesLimit) characters):")
    summary.append(contentsOf: fenced(text))
    writeSummary(summary)
}

// MARK: - Self-test

typealias Check = (name: String, passed: Bool)

func subjectChecks() -> [Check] {
    let long = "Round uses its own build of the SDK: " + String(repeating: "more text ", count: 30) + "end"
    let wordCut = summarize(Array(repeating: "word", count: 400).joined(separator: " "))
    let body = "Why.\n\nTester-Note: One.\nCo-Authored-By: A <a@example.com>\n"
    let log = "\u{1E}aaaa111\u{1F}bbbb222\u{1F}MATRIX-2: b\u{1F}\(body)\u{1F}\n\nApp/A.swift\nci/x.swift\n"
        + "\u{1E}cccc333\u{1F}dddd444 eeee555\u{1F}Merge branch 'x'\u{1F}\u{1F}\n"
        + "\u{1E}ffff666\u{1F}\u{1F}first\u{1F}\u{1F}\n\ndocs/a.md\n"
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
        ("no cut at a colon", summarize(long) == long),
        ("word cut near 1000", wordCut.hasSuffix("word…") && (summaryLength - 10 ... summaryLength + 1).contains(wordCut.count)),
        ("hard cut without spaces", summarize(String(repeating: "x", count: 1400)) == String(repeating: "x", count: summaryLength) + "…"),
        ("no story numbers", withoutStoryNumbers("the MATRIX-328 patch (MATRIX-1, MATRIX-2) works") == "the patch works"),
        ("git log body", parsed.first?.body == body && parsed.last?.body == ""),
        ("git log records and files", parsed.count == 3 && parsed[0].files == ["App/A.swift", "ci/x.swift"]),
        ("git log merge", parsed.count == 3 && parsed[1].parents.count == 2 && parsed[0].parents.count == 1),
        ("git log root commit", parsed.last?.parents == [] && parsed.last?.isUnlisted == true),
    ]
}

func testerNoteChecks() -> [Check] {
    [
        ("no note", testerNotes("The tester-note: rule is in CLAUDE.md.\nMore.").isEmpty),
        ("note on two lines", testerNotes("Why.\n\nTester-Note: A card shows.\n  Tap it.\n\nMore.") == ["A card shows. Tap it."]),
        ("two notes and a trailer", testerNotes("Tester-Note: One.\ntester-note: Two: b.\nCo-Authored-By: A") == ["One.", "Two: b."]),
        ("note after the key line", testerNotes("Tester-Note:\nOne.") == ["One."]),
        ("none", isNone("None.") && !isNone("None of the chats")),
    ]
}

func notesChecks() -> [Check] {
    // Newest first, as git log gives them.
    let app = ["MactrixiOS/View.swift"]
    let twoNotes = "Tester-Note: A card shows.\nTester-Note: Links work (MATRIX-340)."
    let commits = [
        Commit(sha: "9000000a", parents: ["8"], subject: "MATRIX-340 review fixes: x", body: "Tester-Note: Larger text.", files: app),
        Commit(sha: "8000000a", parents: ["7"], subject: "MATRIX-340 review fixes: a doc comment", files: app),
        Commit(sha: "7000000a", parents: ["6"], subject: "MATRIX-340: a card", body: twoNotes, files: app),
        Commit(sha: "6000000a", parents: ["5", "x"], subject: "Merge branch 'main'", files: []),
        Commit(sha: "5000000a", parents: ["4"], subject: "MATRIX-336: a test rule", body: "Tester-Note: none", files: app),
        Commit(sha: "4000000a", parents: ["3"], subject: "MATRIX-302: the CI uses Xcode 27.2", files: [".github/x.yml", "ci/a.swift"]),
        Commit(sha: "3000000a", parents: ["2"], subject: "MATRIX-335 review fixes: the steps", files: app),
        Commit(sha: "2000000a", parents: ["1"], subject: "MATRIX-335: Round has the MATRIX-328 patch: no stuck count", files: app),
        Commit(sha: "1000000a", parents: ["0"], subject: "Snapshot stubs: fixed sRGB colors", files: app),
    ]
    func notes(_ commits: [Commit], hasPrevious: Bool = true, limit: Int = notesLimit) -> String {
        notesText(hasPrevious: hasPrevious, commits: commits, limit: limit)
    }
    let many = (1 ... 400).map { number in
        Commit(sha: "\(number)", parents: ["p"], subject: "MATRIX-\(number): " + String(repeating: "é😀 ", count: 30), files: app)
    }
    let limited = notes(many).split(separator: "\n")
    // The header and the "… and N more" line are not notes.
    let shown = limited.count - 2
    let nothing = "This build has no changes that you can see."
    let ciNote = Commit(sha: "1", parents: ["0"], subject: "MATRIX-1: x", body: "Tester-Note: Seen.", files: ["ci/a.swift"])
    return [
        ("all notes of a story, else the subject", notes(commits) == """
        Changes since the previous build:
        - A card shows.
        - Links work.
        - Larger text.
        - Round has the patch: no stuck count
        - Snapshot stubs: fixed sRGB colors
        """),
        ("fallback stories", stories(commits).filter(\.isFallback).map(\.name) == ["MATRIX-335", "1000000"]),
        ("only CI changes", notes([commits[5]]) == nothing),
        ("a CI change with a note", notes([ciNote]).hasSuffix("\n- Seen.")),
        ("only the note none", notes([commits[4]]) == nothing),
        ("no previous build", notes([commits[2]], hasPrevious: false).hasPrefix("The latest changes:\n- A card")),
        ("empty range", notes([]) == nothing),
        ("merges only", notes([commits[3]]) == nothing),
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
    let checks = try subjectChecks() + testerNoteChecks() + notesChecks() + runChecks()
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
