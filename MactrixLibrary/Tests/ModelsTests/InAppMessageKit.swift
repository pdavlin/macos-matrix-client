import Foundation
@testable import Models

/// A place of the banner that the test controls.
@MainActor
final class FakeInAppMessageHost: InAppMessageHost {
    var isOnScreen = true
    var isCovered = false
    var duration = Duration.seconds(4)
    private(set) var alerted: [InAppMessage.ID] = []

    func alert(_ message: InAppMessage) {
        alerted.append(message.id)
    }
}

/// An active scene with the places that a test needs, and its messages.
@MainActor
enum InAppMessageKit {
    /// A scene does not keep its hosts, so the kit does.
    private static var hosts: [FakeInAppMessageHost] = []

    static func message(_ roomId: String = "!a", sender: String = "Ada", text: String = "Hi") -> InAppMessage {
        InAppMessage(
            target: NotificationTarget(roomId: roomId, eventId: "$e"),
            chat: ChatListRowModel(id: roomId, title: "Design"),
            sender: sender,
            text: text
        )
    }

    static func scene(_ places: InAppMessagePlace...) -> (InAppMessageScene, [FakeInAppMessageHost]) {
        let scene = InAppMessageScene()
        scene.phase = .active
        let hosts = places.map { _ in FakeInAppMessageHost() }
        Self.hosts += hosts
        for (place, host) in zip(places, hosts) {
            scene.add(host, at: place)
        }
        return (scene, hosts)
    }

    static func chat(_ roomId: String) -> InAppMessagePlace {
        .screen(.chat(.room(roomId)))
    }

    static func thread(_ roomId: String, _ root: String = "$r") -> InAppMessagePlace {
        .screen(.thread(roomId: roomId, rootEventId: root))
    }
}
