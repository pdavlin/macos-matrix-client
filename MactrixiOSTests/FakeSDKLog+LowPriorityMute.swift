import Foundation
import Models

extension FakeSDKLog {
    /// The merged record in the account data, as another device sees it.
    var lowPriorityMuteRecord: LowPriorityMuteRecord? {
        var replicas = LowPriorityMuteReplicas(device: .ipad)
        let events = DeviceKind.allCases.compactMap { kind in
            accountData[LowPriorityMuteEvent.eventType(of: kind)].map { (kind, $0) }
        }
        try? replicas.read(Dictionary(uniqueKeysWithValues: events), old: accountData[LowPriorityMuteRecord.eventType])
        return replicas.record
    }

    /// The mute, and the entry in the old event, that a Mac from before
    /// MATRIX-306 set on a chat in Low Priority.
    func muteForLowPriority(_ roomID: String) throws {
        var record = try LowPriorityMuteRecord.read(accountData[LowPriorityMuteRecord.eventType])
        record.rooms[roomID] = LowPriorityMuteRecord.Entry(previousMode: .all)
        accountData[LowPriorityMuteRecord.eventType] = try String(bytes: JSONEncoder().encode(record), encoding: .utf8)
        modes[roomID] = .mute
    }
}
