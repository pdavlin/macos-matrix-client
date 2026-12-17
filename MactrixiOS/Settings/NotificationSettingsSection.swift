import SwiftUI
import UIKit

/// Settings > Notifications (MATRIX-299): whether new messages reach this
/// device, and the way to change it.
struct NotificationSettingsSection: View {
    let status: NotificationStatus
    /// Shows the permission prompt.
    let allow: @MainActor () -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
            }
            .accessibilityIdentifier("notificationStatus")
            if status == .notAsked {
                Button("Allow Notifications", action: allow)
                    .accessibilityIdentifier("allowNotificationsButton")
            } else {
                Button("Open iOS Settings", action: openSystemSettings)
                    .accessibilityIdentifier("openNotificationSettingsButton")
            }
        } header: {
            Text("Notifications")
        } footer: {
            if let explanation {
                Text(explanation)
            }
        }
    }

    /// Round's notification page in iOS Settings.
    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        openURL(url)
    }

    private var title: LocalizedStringKey {
        switch status {
        case .unknown: "Checking notifications…"
        case .notAsked: "Notifications need your permission"
        case .refused: "Notifications are off"
        case .hidden: "iOS does not show notifications from Round"
        case .settingUp: "Setting up notifications…"
        case .failed: "Round could not check notifications"
        case .isOn: "Notifications are on"
        }
    }

    private var explanation: LocalizedStringKey? {
        switch status {
        case .unknown:
            nil
        case .notAsked:
            "Until you allow them, you see new messages only while Round is open."
        case .refused:
            "You see new messages only while Round is open. You can turn on notifications in iOS Settings."
        case .hidden:
            "The lock screen, Notification Center, and banners are off for Round. You can turn them on in iOS Settings."
        case .settingUp:
            "Round has your permission. The setup needs an internet connection."
        case .failed:
            "New messages may not reach you while Round is closed. Round tries again each time you open this screen."
        case .isOn:
            "Round can tell you about new messages while it is closed. You can change the sounds and banners in iOS Settings."
        }
    }

    private var systemImage: String {
        switch status {
        case .unknown, .notAsked, .settingUp: "bell"
        case .refused, .hidden: "bell.slash"
        case .failed: "exclamationmark.triangle"
        case .isOn: "bell.badge"
        }
    }
}
