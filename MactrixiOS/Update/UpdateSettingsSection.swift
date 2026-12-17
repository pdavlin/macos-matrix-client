import Models
import SwiftUI

/// Settings > Build (MATRIX-320): the installed build, and a newer one in
/// TestFlight, also after the user closed the pill.
struct UpdateSettingsSection: View {
    /// The installed build.
    let installed: String
    /// The newer one, or nil.
    let available: TestFlightBuild?
    let update: @MainActor () -> Void

    var body: some View {
        Section("Build") {
            LabeledContent("Installed", value: installed)
                .accessibilityIdentifier("installedBuild")
            if let available {
                LabeledContent("Available", value: available.text)
                    .accessibilityIdentifier("availableBuild")
                Button("Update in TestFlight", action: update)
                    .accessibilityIdentifier("settingsUpdateButton")
            }
        }
    }
}
