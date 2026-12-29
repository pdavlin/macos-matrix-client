import Foundation

/// The switch "Share usage data with the Round agent" (MATRIX-330, Settings
/// on the Mac and on iOS).
///
/// Stored with `@AppStorage` under `storageKey`. The key is a persisted user
/// setting: do not rename it. A key that was never written reads as the
/// default, on. Off stops capture and upload, and deletes the local store
/// (`AnalyticsRecorder`).
public enum UsageDataPreferences {
    /// `UserDefaults` key of the switch.
    public static let storageKey = "sharesUsageData"
    /// The value when the user never changed it.
    public static let defaultValue = true

    /// The stored value, or the default.
    public static func isOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: storageKey) as? Bool ?? defaultValue
    }
}
