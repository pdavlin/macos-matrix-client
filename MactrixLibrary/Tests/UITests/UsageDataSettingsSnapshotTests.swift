import AppKit
import Models
import SnapshotTesting
import SwiftUI
import Testing
@testable import UI

/// Snapshots for Settings > Usage Data on the Mac (MATRIX-330).
///
/// Each test reads the switch from its own `UserDefaults` suite, so the
/// snapshot never depends on the test host's standard defaults. The
/// 450-point width matches the frame `SettingsView` gives its tabs.
@MainActor
struct UsageDataSettingsSnapshotTests {
    private func isolatedDefaults(suite: String, sharesUsageData: Bool?) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        if let sharesUsageData {
            defaults.set(sharesUsageData, forKey: UsageDataPreferences.storageKey)
        }
        return defaults
    }

    private func assertPinnedSnapshot(of view: some View, testName: String = #function) {
        let controller = NSHostingController(rootView: view.frame(width: 450).padding())
        controller.view.frame.size = controller.view.fittingSize
        // Pin the appearance so the snapshot does not flip with light/dark mode.
        controller.view.appearance = NSAppearance(named: .aqua)
        assertSnapshot(of: controller, as: .scaledImage, testName: testName)
    }

    /// A user who never opened the tab sees the switch on.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func defaultOn() throws {
        let defaults = try isolatedDefaults(suite: "UsageDataSettingsSnapshotTests.default", sharesUsageData: nil)
        assertPinnedSnapshot(of: Form { UsageDataSettingsSection(store: defaults) })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func off() throws {
        let defaults = try isolatedDefaults(suite: "UsageDataSettingsSnapshotTests.off", sharesUsageData: false)
        assertPinnedSnapshot(of: Form { UsageDataSettingsSection(store: defaults) })
    }
}
