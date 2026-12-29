import Models
import SwiftUI

/// The switch "Share usage data with the Round agent" (MATRIX-330): a
/// section of Settings > Usage Data on the Mac and of the iOS Settings.
///
/// Stored with `@AppStorage` under `UsageDataPreferences.storageKey`.
/// `AnalyticsRecorder` reads the key at each change of the defaults, so
/// off stops capture and upload at once and deletes the local store. This
/// view only edits the setting.
///
/// The view lives in the UI library so that both apps and the snapshot
/// tests use the shipped view.
public struct UsageDataSettingsSection: View {
    @AppStorage private var sharesUsageData: Bool

    /// - Parameter store: the defaults store to read and write. `nil` uses
    ///   `UserDefaults.standard`; tests pass an isolated suite.
    public init(store: UserDefaults? = nil) {
        _sharesUsageData = AppStorage(
            wrappedValue: UsageDataPreferences.defaultValue,
            UsageDataPreferences.storageKey,
            store: store
        )
    }

    public var body: some View {
        Section {
            Toggle("Share usage data with the Round agent", isOn: $sharesUsageData)
                .accessibilityIdentifier("shareUsageDataSwitch")
        } footer: {
            // iOS: the form's own footer style, as the Notifications
            // section. The Mac form shows a footer in the primary color.
            #if os(macOS)
                Text(Self.footer)
                    .foregroundStyle(.secondary)
            #else
                Text(Self.footer)
            #endif
        }
    }

    static let footer: LocalizedStringKey = """
    Round records how you use the app: the chats you open, the messages you send, failures, and wait times. \
    It records no message text, no search text, and no names. The Round agent uses this data to find problems \
    and fix them. Off deletes the data on this device.
    """
}
