@testable import MactrixiOS
import UserNotifications
import XCTest

/// MATRIX-299: what Settings > Notifications says.
final class NotificationStatusTests: XCTestCase {
    private func status(
        _ permission: UNAuthorizationStatus?,
        isShown: Bool = true,
        isRegistered: Bool = false,
        hasFailed: Bool = false
    ) -> NotificationStatus {
        NotificationStatus(permission: permission, isShown: isShown, isRegistered: isRegistered, hasFailed: hasFailed)
    }

    func testNotificationsAreOnOnlyWithPermissionAndRegistration() {
        XCTAssertEqual(status(.authorized, isRegistered: true), .isOn)
        XCTAssertEqual(status(.provisional, isRegistered: true), .isOn)
        XCTAssertEqual(status(.authorized), .settingUp)
        XCTAssertEqual(status(.authorized, hasFailed: true), .failed)
    }

    /// The device stays registered when the user turns notifications off in
    /// iOS Settings.
    func testNoPermissionCountsMoreThanTheRegistration() {
        XCTAssertEqual(status(.denied, isRegistered: true), .refused)
        XCTAssertEqual(status(.notDetermined, hasFailed: true), .notAsked)
        XCTAssertEqual(status(nil, isRegistered: true), .unknown)
    }

    /// The user can allow notifications and turn off each place that shows
    /// them.
    func testNotificationsThatIOSShowsNowhereAreNotOn() {
        XCTAssertEqual(status(.authorized, isShown: false, isRegistered: true), .hidden)
        XCTAssertEqual(status(.authorized, isShown: false, hasFailed: true), .hidden)
        XCTAssertEqual(status(.denied, isShown: false), .refused)
        XCTAssertEqual(status(.notDetermined, isShown: false), .notAsked)
    }

    func testOnePlaceIsEnoughToShowNotifications() {
        typealias Setting = UNNotificationSetting
        func isShown(_ banners: Setting, _ lockScreen: Setting, _ center: Setting) -> Bool {
            NotificationStatus.isShown(banners: banners, lockScreen: lockScreen, notificationCenter: center)
        }
        XCTAssertTrue(isShown(.enabled, .disabled, .disabled))
        XCTAssertTrue(isShown(.disabled, .enabled, .disabled))
        XCTAssertTrue(isShown(.disabled, .disabled, .enabled))
        XCTAssertFalse(isShown(.disabled, .disabled, .disabled))
        XCTAssertFalse(isShown(.disabled, .notSupported, .disabled))
    }

    /// A later try that fails does not undo a registration that worked.
    func testAFailureAfterARegistrationKeepsNotificationsOn() {
        XCTAssertEqual(status(.authorized, isRegistered: true, hasFailed: true), .isOn)
    }
}
