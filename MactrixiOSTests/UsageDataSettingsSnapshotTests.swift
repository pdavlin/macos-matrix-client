import Models
import SwiftUI
import UI
import UIKit
import XCTest

/// MATRIX-330: the switch "Share usage data with the Round agent" in the
/// iOS Settings, on and off. The whole Settings screen, with the section in
/// it, is in `UpdatePillSnapshotTests`.
@MainActor
final class UsageDataSettingsSnapshotTests: SnapshotTestCase {
    func testOnLight() throws {
        try assertScreen(of: form(sharesUsageData: true), .light)
    }

    func testOffDark() throws {
        try assertScreen(of: form(sharesUsageData: false), .dark)
    }

    /// Each test has its own defaults, so the picture does not depend on
    /// the test host's standard defaults.
    private func form(sharesUsageData: Bool, function: String = #function) throws -> some View {
        let suite = "UsageDataSettingsSnapshotTests.\(function)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defaults.set(sharesUsageData, forKey: UsageDataPreferences.storageKey)
        return NavigationStack {
            Form {
                UsageDataSettingsSection(store: defaults)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
