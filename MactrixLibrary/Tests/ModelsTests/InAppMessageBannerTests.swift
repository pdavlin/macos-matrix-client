import Foundation
@testable import Models
import Testing

private typealias Kit = InAppMessageKit

/// MATRIX-298: when the banner shows, waits, and leaves.
@MainActor
struct InAppMessageBannerTests {
    // MARK: The banner

    @Test func bannerLeavesAfterItsTime() {
        let (scene, hosts) = Kit.scene(Kit.chat("!b"))
        scene.showChat(.room("!b"))
        let message = Kit.message()
        scene.show(message)
        #expect(scene.message(at: Kit.chat("!b")) == message)
        #expect(hosts[0].alerted == [message.id])
        scene.advance(by: .milliseconds(3900))
        #expect(scene.message != nil)
        scene.advance(by: .milliseconds(100))
        #expect(scene.message == nil)
        #expect(!scene.isWaiting)
    }

    @Test func fingerOnTheBannerStopsItsTime() {
        let (scene, _) = Kit.scene(Kit.chat("!b"))
        scene.showChat(.room("!b"))
        scene.show(Kit.message())
        scene.advance(by: .seconds(3))
        scene.isHeld = true
        scene.advance(by: .seconds(60))
        #expect(scene.message != nil)
        scene.isHeld = false
        scene.advance(by: .milliseconds(2900))
        #expect(scene.message != nil)
        scene.advance(by: .milliseconds(200))
        #expect(scene.message == nil)
    }

    @Test func newMessageReplacesTheOldOneAndItsTimer() {
        let (scene, _) = Kit.scene(Kit.chat("!b"))
        scene.showChat(.room("!b"))
        let (first, second) = (Kit.message(), Kit.message(text: "Again"))
        scene.show(first)
        scene.advance(by: .seconds(3))
        scene.show(second)
        scene.advance(by: .seconds(3))
        scene.dismiss(first.id)
        #expect(scene.message == second)
        scene.dismiss(second.id)
        #expect(scene.message == nil)
    }

    @Test func tapKeepsTheTargetAndTakesTheBannerAway() {
        let (scene, _) = Kit.scene(Kit.chat("!b"))
        scene.showChat(.room("!b"))
        let message = Kit.message()
        scene.show(message)
        scene.open(message)
        #expect(scene.message == nil)
        #expect(!scene.isWaiting)
        #expect(scene.opened.pending == message.target)
    }

    // MARK: Something covers the screen

    @Test func messageWaitsUnderASheet() {
        let (scene, hosts) = Kit.scene(Kit.chat("!b"))
        scene.showChat(.room("!b"))
        hosts[0].isCovered = true
        let (first, second) = (Kit.message(), Kit.message(text: "Again"))
        scene.show(first)
        scene.advance(by: .seconds(60))
        scene.show(second)
        scene.advance(by: .seconds(60))
        #expect(scene.message == nil)
        #expect(scene.isWaiting)
        #expect(hosts[0].alerted.isEmpty)

        // The sheet closes: the newest message, with its whole time.
        hosts[0].isCovered = false
        scene.advance(by: .milliseconds(200))
        #expect(scene.message == second)
        #expect(hosts[0].alerted == [second.id])
        scene.advance(by: .milliseconds(3900))
        #expect(scene.message == second)
        scene.advance(by: .milliseconds(100))
        #expect(scene.message == nil)
    }

    @Test func sheetOverTheBannerStopsItsTime() {
        let (scene, hosts) = Kit.scene(Kit.chat("!b"))
        scene.showChat(.room("!b"))
        scene.show(Kit.message())
        scene.advance(by: .seconds(1))
        hosts[0].isCovered = true
        scene.advance(by: .seconds(60))
        hosts[0].isCovered = false
        scene.advance(by: .milliseconds(2900))
        #expect(scene.message != nil)
        #expect(hosts[0].alerted.count == 1)
        scene.advance(by: .milliseconds(200))
        #expect(scene.message == nil)
    }

    @Test func openedChatEndsTheWait() {
        let (scene, hosts) = Kit.scene(Kit.chat("!b"), Kit.chat("!a"))
        scene.showChat(.room("!b"))
        hosts[0].isCovered = true
        scene.show(Kit.message())
        scene.showChat(.room("!a"))
        #expect(!scene.isWaiting)
        scene.showChat(.room("!b"))
        hosts[0].isCovered = false
        scene.advance(by: .seconds(1))
        #expect(scene.message == nil)
    }

    /// Control Center, then the background.
    @Test func messageWaitsWhileTheSceneIsNotActive() {
        let (scene, hosts) = Kit.scene(Kit.chat("!b"))
        scene.showChat(.room("!b"))
        hosts[0].isCovered = true
        scene.show(Kit.message())
        scene.phase = .background
        hosts[0].isCovered = false
        scene.advance(by: .seconds(60))
        #expect(scene.message == nil)
        scene.phase = .active
        #expect(scene.message != nil)
        // The user saw this one, so it does not come back.
        scene.phase = .background
        scene.phase = .active
        #expect(scene.message == nil)
    }

    // MARK: The screen changes

    /// A message that arrives while a screen closes shows on the next one.
    @Test func hardlySeenBannerGoesToTheNextScreen() {
        let (scene, hosts) = Kit.scene(.screen(.settings), Kit.chat("!b"))
        scene.showChat(.room("!b"))
        scene.appeared(.screen(.settings))
        let message = Kit.message()
        scene.show(message)
        #expect(scene.message(at: .screen(.settings)) == message)
        scene.advance(by: .milliseconds(200))
        scene.disappeared(.screen(.settings))
        #expect(scene.message(at: Kit.chat("!b")) == message)
        #expect(hosts[1].alerted == [message.id])
    }

    @Test func seenBannerGoesAwayWithItsScreen() {
        let (scene, _) = Kit.scene(Kit.chat("!b"), Kit.thread("!b"))
        scene.showChat(.room("!b"))
        scene.show(Kit.message())
        scene.advance(by: .seconds(1))
        // A report that changes nothing keeps the banner.
        scene.showChat(.room("!b"))
        scene.appeared(Kit.chat("!b"))
        #expect(scene.message != nil)
        scene.appeared(Kit.thread("!b"))
        #expect(scene.message == nil)
        #expect(!scene.isWaiting)
    }
}
