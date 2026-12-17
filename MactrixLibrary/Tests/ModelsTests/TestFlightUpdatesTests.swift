import Foundation
@testable import Models
import Testing

/// MATRIX-320: the build numbers of the TestFlight workflow, and the answer
/// of GitHub. The answers here are made by hand, with the keys of a real one.
struct TestFlightBuildTests {
    @Test func buildsCompareByNumberAndNotByText() throws {
        let sorted = try ["99.1", "100.1", "148.1", "148.2", "148.10", "149.1"].map { try #require(TestFlightBuild($0)) }
        #expect(sorted.shuffled().sorted() == sorted)
        #expect(sorted.map(\.text) == ["99.1", "100.1", "148.1", "148.2", "148.10", "149.1"])
    }

    /// "1" is the number of each build that is not from the workflow.
    @Test(arguments: ["", "1", "148", "148.", ".1", "148.1.2", "148.a", "-1.1", "+148.1", "148.1 ", "99999999999999999999.1"])
    func anotherFormIsNoBuild(_ text: String) {
        #expect(TestFlightBuild(text) == nil)
    }
}

struct TestFlightRunsTests {
    private static func run(
        _ number: Int,
        attempt: Int = 1,
        conclusion: String = "\"success\"",
        branch: String = "main",
        path: String = ".github/workflows/testflight.yml"
    ) -> String {
        """
        {"id": 1, "name": "iOS - TestFlight", "head_branch": "\(branch)", "path": "\(path)",
         "run_number": \(number), "run_attempt": \(attempt), "status": "completed", "conclusion": \(conclusion),
         "created_at": "2026-12-17T19:41:04Z", "actor": {"login": "sam"}, "head_commit": {"id": "0", "message": "Text"}}
        """
    }

    private static func newest(_ runs: String..., status: Int = 200) -> TestFlightBuild? {
        let answer = "{\"total_count\": 32, \"workflow_runs\": [\(runs.joined(separator: ","))]}"
        return TestFlightRuns.newestBuild(in: Data(answer.utf8), status: status)
    }

    @Test func theNumberIsTheRunAnd100AndTheAttempt() {
        #expect(Self.newest(Self.run(47)) == TestFlightBuild(run: 147, attempt: 1))
        #expect(Self.newest(Self.run(48, attempt: 2))?.text == "148.2")
    }

    @Test func noGoodRunGivesNoBuild() {
        #expect(Self.newest() == nil)
        #expect(Self.newest(Self.run(47, conclusion: "null")) == nil)
        #expect(Self.newest(Self.run(47, conclusion: "\"failure\"")) == nil)
        #expect(Self.newest(Self.run(47, branch: "other")) == nil)
        #expect(Self.newest(Self.run(47, path: ".github/workflows/xcode-build.yml")) == nil)
    }

    /// GitHub ignores the filter: the newest good run counts.
    @Test func aRunThatStillWorksDoesNotCount() {
        #expect(Self.newest(Self.run(49, conclusion: "null"), Self.run(47), Self.run(48))?.text == "148.1")
    }

    /// 404: the repo is private or gone. 403 and 429: too many requests.
    @Test(arguments: [304, 403, 404, 429, 500])
    func anErrorGivesNoBuild(status: Int) {
        #expect(Self.newest(Self.run(47), status: status) == nil)
    }

    @Test(arguments: [
        "",
        "<html></html>",
        "[]",
        "{}",
        "{\"message\": \"Not Found\", \"status\": \"404\"}",
        "{\"workflow_runs\": null}",
        "{\"workflow_runs\": [{\"run_number\": \"47\"}]}",
    ])
    func aChangedAnswerGivesNoBuild(_ answer: String) {
        #expect(TestFlightRuns.newestBuild(in: Data(answer.utf8), status: 200) == nil)
    }

    /// The whole request, so a new header or parameter needs a change here.
    @Test func theRequestTellsNothingAboutTheUser() throws {
        let request = try #require(TestFlightRuns.request)
        #expect(request.url?.absoluteString == """
        https://api.github.com/repos/pdavlin/macos-matrix-client/actions/workflows/testflight.yml/runs\
        ?branch=main&status=success&per_page=1
        """)
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(!request.httpShouldHandleCookies)
        #expect(request.allHTTPHeaderFields == [
            "Accept": "application/vnd.github+json",
            "Accept-Language": "en",
            "User-Agent": "Round",
            "X-GitHub-Api-Version": "2022-11-28",
        ])
    }
}

/// MATRIX-320: when the app checks, and when the pill shows. The clock is the
/// test's, and the answers are too, so no test waits for real time.
@MainActor
struct TestFlightUpdatesTests {
    @MainActor
    private final class World {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var answer: TestFlightBuild?
        var memory = TestFlightUpdateMemory()
        private(set) var checks = 0
        /// Whether GitHub does not answer until `sendAnswer()`.
        var holdsAnswer = false
        private var heldAnswer: CheckedContinuation<Void, Never>?

        func sendAnswer() {
            heldAnswer?.resume()
            heldAnswer = nil
        }

        /// A new launch of the build `installed`, with the memory of the last
        /// one.
        func launch(_ installed: String?) -> TestFlightUpdates? {
            TestFlightUpdates(
                installed: installed,
                memory: memory,
                save: { self.memory = $0 },
                clock: { self.now },
                newestBuild: {
                    self.checks += 1
                    if self.holdsAnswer {
                        await withCheckedContinuation { self.heldAnswer = $0 }
                    }
                    return self.answer
                }
            )
        }

        func activate(_ updates: TestFlightUpdates) async {
            updates.appBecameActive()
            await updates.finishCheck()
        }
    }

    private let world = World()

    private static let minute: TimeInterval = 60
    private static let hour = 60 * minute

    private static func build(_ text: String) throws -> TestFlightBuild {
        try #require(TestFlightBuild(text))
    }

    @Test func aNewerBuildShowsThePill() async throws {
        let updates = try #require(world.launch("147.1"))
        #expect(!updates.showsPill)
        world.answer = try Self.build("148.1")
        await world.activate(updates)
        #expect(updates.available?.text == "148.1")
        #expect(updates.showsPill)
    }

    @Test(arguments: ["148.1", "147.2", "99.1"])
    func theSameOrAnOlderBuildShowsNothing(_ newest: String) async throws {
        let updates = try #require(world.launch("148.1"))
        world.answer = try Self.build(newest)
        await world.activate(updates)
        #expect(world.checks == 1)
        #expect(updates.available == nil)
        #expect(!updates.showsPill)
    }

    @Test func theAppChecksAtMostOnceInAnHour() async throws {
        let updates = try #require(world.launch("147.1"))
        await world.activate(updates)
        world.now += Self.hour - 1
        await world.activate(updates)
        #expect(world.checks == 1)
        // Also after a new launch.
        try await world.activate(#require(world.launch("147.1")))
        #expect(world.checks == 1)
        world.now += 1
        await world.activate(updates)
        #expect(world.checks == 2)
    }

    /// The scenes of an iPad become active at the same time.
    @Test func twoActivationsMakeOneCheck() async throws {
        let updates = try #require(world.launch("147.1"))
        updates.appBecameActive()
        updates.appBecameActive()
        await updates.finishCheck()
        #expect(world.checks == 1)
    }

    /// A check that fails waits an hour too, and keeps the last answer.
    @Test func aFailedCheckIsSilent() async throws {
        let updates = try #require(world.launch("147.1"))
        world.answer = try Self.build("148.1")
        await world.activate(updates)
        world.answer = nil
        world.now += Self.hour
        await world.activate(updates)
        world.now += Self.minute
        await world.activate(updates)
        #expect(world.checks == 2)
        #expect(updates.available?.text == "148.1")
    }

    /// iOS suspended the app in the middle of a check, for more than an hour.
    @Test func noSecondCheckStartsWhileOneRuns() async throws {
        let updates = try #require(world.launch("147.1"))
        world.holdsAnswer = true
        updates.appBecameActive()
        while world.checks == 0 {
            await Task.yield()
        }
        world.now += 2 * Self.hour
        updates.appBecameActive()
        world.answer = try Self.build("148.1")
        world.holdsAnswer = false
        world.sendAnswer()
        await updates.finishCheck()
        #expect(world.checks == 1)
        #expect(updates.available?.text == "148.1")

        await world.activate(updates)
        #expect(world.checks == 2, "The next activation checks again")
    }

    @Test(arguments: ["1", "1.0.0", nil])
    func aBuildThatIsNotFromTheWorkflowHasNoUpdates(_ installed: String?) {
        #expect(world.launch(installed) == nil)
    }

    @Test func theCloseButtonHidesThePillFor4HoursAlsoForANewerBuild() async throws {
        let updates = try #require(world.launch("147.1"))
        world.answer = try Self.build("148.1")
        await world.activate(updates)
        updates.closePill()
        #expect(!updates.showsPill)
        #expect(updates.available?.text == "148.1", "Settings still has it")

        world.answer = try Self.build("149.1")
        world.now += 4 * Self.hour - 1
        await world.activate(updates)
        #expect(updates.available?.text == "149.1")
        #expect(!updates.showsPill)
        #expect(try #require(world.launch("147.1")).showsPill == false, "Also after a new launch")

        world.now += 1
        #expect(!updates.showsPill, "Only an activation brings it back")
        await world.activate(updates)
        #expect(updates.showsPill)
    }

    /// The first launch of the new build has the pill's memory of the old
    /// one, and no check is due.
    @Test func afterTheUpdateThePillIsGone() async throws {
        world.answer = try Self.build("148.1")
        try await world.activate(#require(world.launch("147.1")))
        let stillOld = try #require(world.launch("147.1"))
        #expect(stillOld.showsPill, "A new launch within the hour keeps the pill")
        let updated = try #require(world.launch("148.1"))
        await world.activate(updated)
        #expect(world.checks == 1)
        #expect(updated.available == nil)
        #expect(!updated.showsPill)
    }

    /// The clock was ahead and is correct again.
    @Test func aTimeInTheFutureDoesNotCount() async throws {
        world.memory = try TestFlightUpdateMemory(
            lastCheck: world.now + Self.hour,
            newest: Self.build("148.1"),
            pillClosed: world.now + Self.hour
        )
        let updates = try #require(world.launch("147.1"))
        #expect(updates.showsPill)
        await world.activate(updates)
        #expect(world.checks == 1)
    }

    @Test func theMemoryIsTheSameAfterAWriteAndARead() throws {
        let memory = try TestFlightUpdateMemory(lastCheck: world.now, newest: Self.build("148.2"), pillClosed: world.now)
        let data = try JSONEncoder().encode(memory)
        #expect(try JSONDecoder().decode(TestFlightUpdateMemory.self, from: data) == memory)
    }
}
