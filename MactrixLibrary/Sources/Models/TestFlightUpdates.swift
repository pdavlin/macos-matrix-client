import Foundation
import Observation

/// What the app keeps about TestFlight updates between launches (MATRIX-320),
/// and the rules for when to check and when to show the pill.
public struct TestFlightUpdateMemory: Codable, Equatable, Sendable {
    /// At most one check in this time.
    static let checkInterval: TimeInterval = 60 * 60
    /// How long the close button hides the pill, also for a newer build: each
    /// push to main makes a build.
    static let closedTime: TimeInterval = 4 * 60 * 60

    public var lastCheck: Date?
    public var newest: TestFlightBuild?
    public var pillClosed: Date?

    public init(lastCheck: Date? = nil, newest: TestFlightBuild? = nil, pillClosed: Date? = nil) {
        self.lastCheck = lastCheck
        self.newest = newest
        self.pillClosed = pillClosed
    }

    func isCheckDue(at now: Date) -> Bool {
        !Self.isRecent(lastCheck, at: now, within: Self.checkInterval)
    }

    func isPillClosed(at now: Date) -> Bool {
        Self.isRecent(pillClosed, at: now, within: Self.closedTime)
    }

    /// A date after `now` is from a clock that was ahead, and does not count.
    private static func isRecent(_ date: Date?, at now: Date, within time: TimeInterval) -> Bool {
        guard let date else { return false }
        return date <= now && now < date.addingTimeInterval(time)
    }
}

/// Tells the iPhone app about a newer TestFlight build (MATRIX-320).
///
/// It checks when the app becomes active, at most one time each hour, and a
/// check that fails is silent. The views read `available` and `showsPill`.
@MainActor @Observable
public final class TestFlightUpdates {
    /// The build that runs.
    public let installed: TestFlightBuild

    private var memory: TestFlightUpdateMemory {
        didSet {
            if memory != oldValue { save(memory) }
        }
    }

    /// The time of the last activation: the pill comes back at an activation
    /// and not while the user reads the list.
    private var now: Date

    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private let save: (TestFlightUpdateMemory) -> Void
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let newestBuild: @MainActor () async -> TestFlightBuild?

    /// - Parameters:
    ///   - installed: the `CFBundleVersion`. Nil for a build that the
    ///     TestFlight workflow did not make: it never checks.
    ///   - newestBuild: asks for the newest build. Nil: no answer.
    public init?(
        installed: String?,
        memory: TestFlightUpdateMemory,
        save: @escaping (TestFlightUpdateMemory) -> Void,
        clock: @escaping () -> Date = { .now },
        newestBuild: @escaping @MainActor () async -> TestFlightBuild?
    ) {
        guard let installed = installed.flatMap(TestFlightBuild.init) else { return nil }
        self.installed = installed
        self.memory = memory
        self.save = save
        self.clock = clock
        self.newestBuild = newestBuild
        now = clock()
    }

    /// The newer build, or nil. After the update it is the installed one.
    public var available: TestFlightBuild? {
        memory.newest.flatMap { $0 > installed ? $0 : nil }
    }

    public var showsPill: Bool {
        available != nil && !memory.isPillClosed(at: now)
    }

    public func closePill() {
        now = clock()
        memory.pillClosed = now
    }

    /// Call it when a scene of the app becomes active. No second check starts
    /// while one runs: iOS can suspend the app for hours in the middle of one.
    public func appBecameActive() {
        now = clock()
        guard check == nil, memory.isCheckDue(at: now) else { return }
        // Before the answer, so a check that fails also waits an hour.
        memory.lastCheck = now
        check = Task {
            defer { check = nil }
            guard let newest = await newestBuild() else { return }
            memory.newest = newest
        }
    }

    /// Waits for the check that runs, for tests.
    func finishCheck() async {
        await check?.value
    }
}
