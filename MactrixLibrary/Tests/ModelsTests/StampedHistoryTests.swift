import Foundation
@testable import Models
import Testing

/// MATRIX-306: random histories of three devices that merge their events. The
/// clocks are one day behind, one day ahead, and correct. The seeds are fixed,
/// so a failure comes again.
struct StampedHistoryTests {
    private static let seeds: Range<UInt64> = 0 ..< 400

    /// - Parameters:
    ///   - longestStep: the longest time between two steps, in milliseconds.
    ///     With days between them a device has no sync for months.
    ///   - losesAnswers: the server takes a write and the device gets an error.
    @Test(arguments: [5000, History.day, 12 * History.day], [false, true])
    func everyDeviceShowsTheNewestChange(longestStep: Int64, losesAnswers: Bool) {
        for seed in Self.seeds {
            var history = History(seed: seed, longestStep: longestStep, losesAnswers: losesAnswers)
            if let failure = history.run(steps: 25) {
                Issue.record("seed \(seed): \(failure)\n\(history.log.joined(separator: "\n"))")
                return
            }
        }
    }
}

/// One random history.
private struct History {
    typealias Map = StampedMap<InboxRegisterKey>
    typealias Value = InboxRegisterKey.Value

    static let day: Int64 = 24 * 60 * 60 * 1000
    private static let keys = ["!a", "!b"].map { InboxRegisterKey(roomId: $0, register: .placement) }
    /// The chat that each device changes in the rounds of the cleanup.
    private static let lastKey = InboxRegisterKey(roomId: "!last", register: .placement)

    private struct Device {
        let clockError: Int64
        /// The events of the last sync.
        var store: [Map]
        var replicas = StampedReplicas<InboxRegisterKey>()
    }

    private(set) var log: [String] = []
    private let longestStep: Int64
    private let losesAnswers: Bool
    private var random: SplitMix64
    private var now: Int64 = 1_765_000_000_000
    /// The event of each device on the server.
    private var server: [Map] = []
    private var devices: [Device] = []
    /// Every change, with no cleanup.
    private var all = Map()

    /// Each device starts with entries that are 0 to 400 days old.
    init(seed: UInt64, longestStep: Int64, losesAnswers: Bool) {
        random = SplitMix64(seed: seed)
        self.longestStep = longestStep
        self.losesAnswers = losesAnswers
        for _ in 0 ..< 3 {
            var event = Map()
            for key in Self.keys where Bool.random(using: &random) {
                let time = now - Int64.random(in: 0 ... 400 * Self.day, using: &random)
                event.entries[key] = .init(value: newValue(at: time), stamp: time)
            }
            server.append(event)
            all.merge(event)
        }
        devices = [-Self.day, Self.day, 0].map { Device(clockError: $0, store: server) }
        for index in devices.indices {
            sync(index)
        }
        log = ["start \(server)"]
    }

    /// Returns what went wrong.
    mutating func run(steps: Int) -> String? {
        for _ in 0 ..< steps {
            now += Int64.random(in: 1 ... longestStep, using: &random)
            let index = Int.random(in: 0 ..< 3, using: &random)
            let key = Self.keys[Int.random(in: 0 ..< 2, using: &random)]
            let failure: String?
            switch Int.random(in: 0 ..< 10, using: &random) {
            case 0 ..< 3:
                log.append("\(now) sync \(index)")
                sync(index)
                failure = nil
            case 3:
                // The last write is not in memory, and the first write of the
                // launch waits for sync.
                log.append("\(now) restart \(index)")
                devices[index].replicas = .init()
                sync(index)
                failure = nil
            case 4, 5:
                failure = change(key, to: nil, kind: .automatic, on: index)
            default:
                failure = change(key, to: newValue(at: now), kind: .action, on: index)
            }
            if let failure { return failure }
        }
        for index in devices.indices {
            sync(index)
        }
        let shown = devices.map { live($0.replicas.merged) }
        guard shown[0] == shown[1], shown[1] == shown[2] else { return "the devices do not agree: \(shown)" }
        // After an error the device makes its next event without the change,
        // so only the devices must agree.
        guard losesAnswers || shown[0] == live(all) else { return "shown \(shown[0]), newest \(live(all))" }
        return cleanUp(shown: shown[0])
    }

    /// Each device writes one time a month, before it sees the writes of the
    /// others. No removal stays on the server, and the chats do not change.
    private mutating func cleanUp(shown: [InboxRegisterKey: Value]) -> String? {
        for _ in 0 ..< 5 {
            now += 32 * Self.day
            for index in devices.indices {
                if let failure = change(Self.lastKey, to: .archived(at: now), kind: .action, on: index) { return failure }
            }
            for index in devices.indices {
                sync(index)
            }
        }
        guard server.allSatisfy({ event in event.entries.values.allSatisfy { $0.value != nil } }) else {
            return "a removal stays: \(server)"
        }
        let after = devices.map { live($0.replicas.merged).filter { $0.key != Self.lastKey } }
        return after.allSatisfy { $0 == shown } ? nil : "shown \(shown), after the cleanup \(after)"
    }

    private mutating func change(_ key: InboxRegisterKey, to value: Value?, kind: StampedChangeKind, on index: Int) -> String? {
        let clock = InboxRoomState.date(milliseconds: now + devices[index].clockError)
        guard let event = devices[index].replicas.event(after: [(key, value)], kind: kind, now: clock) else { return nil }
        let losesAnswer = losesAnswers && Int.random(in: 0 ..< 6, using: &random) == 0
        log.append("\(now) \(index) \(kind) \(key.roomId) \(String(describing: value)) losesAnswer=\(losesAnswer)")
        guard let entry = event.entries[key], entry.value == value else { return "the event does not have the change" }
        server[index] = event
        all.merge(Map([key: entry]))
        guard !losesAnswer else { return nil }
        devices[index].replicas.didWrite(event)
        // The store is as old as before, and the app reads it again.
        read(index)
        let shown = devices[index].replicas.merged.entries[key]?.value
        return shown == value ? nil : "the device shows \(String(describing: shown)) before the echo"
    }

    private mutating func sync(_ index: Int) {
        devices[index].store = server
        read(index)
    }

    private mutating func read(_ index: Int) {
        let events = Dictionary(uniqueKeysWithValues: zip(DeviceKind.allCases, devices[index].store))
        devices[index].replicas.read(events, device: DeviceKind.allCases[index])
    }

    private mutating func newValue(at time: Int64) -> Value? {
        switch Int.random(in: 0 ..< 3, using: &random) {
        case 0: nil
        case 1: .archived(at: time)
        default: .snoozed(until: time + Self.day, at: time)
        }
    }

    private func live(_ map: Map) -> [InboxRegisterKey: Value] {
        map.entries.compactMapValues(\.value)
    }
}
