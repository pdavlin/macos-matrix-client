import Models
#if os(iOS)
    import UIKit
#endif

@MainActor
extension DeviceKind {
    /// The kind of this device.
    static var current: DeviceKind {
        #if os(iOS)
            UIDevice.current.userInterfaceIdiom == .phone ? .iphone : .ipad
        #else
            .mac
        #endif
    }
}

extension MatrixClient {
    /// Waits until the room list has run once in this launch (MATRIX-306).
    ///
    /// The first write of an account data event that this device owns starts
    /// from the local store. Before the first sync, the store can lack this
    /// device's last write of the launch before, and the write would remove
    /// it. After that, this device keeps its own writes in memory.
    ///
    /// - Returns: false when there is no network, or after `timeout`.
    func waitForFirstSync(timeout: Duration = .seconds(10)) async -> Bool {
        await waitForSync(timeout: timeout) { $0.roomListHasRun }
    }

    /// Waits until the room list runs now (MATRIX-306).
    ///
    /// Not only the first sync of the launch: iOS stops sync in the
    /// background, and the user can change a chat on another device in that
    /// time. The end of a Low Priority mute depends on the newest mode and
    /// record, so it waits for the sync after the return too.
    ///
    /// - Returns: false when there is no network, or after `timeout`.
    func waitForCurrentStore(timeout: Duration = .seconds(10)) async -> Bool {
        await waitForSync(timeout: timeout) { $0.roomListServiceState == .running }
    }

    private func waitForSync(timeout: Duration, until isReady: (MatrixClient) -> Bool) async -> Bool {
        let end = ContinuousClock.now + timeout
        while !isReady(self) {
            guard !sessionHasEnded, !Task.isCancelled, syncState != .offline, ContinuousClock.now < end else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return !sessionHasEnded
    }
}
