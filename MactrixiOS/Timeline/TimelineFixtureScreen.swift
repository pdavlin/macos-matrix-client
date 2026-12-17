import Core
import Models
import SwiftUI

#if DEBUG
    /// The container and composer on a scripted feed: sender runs, day
    /// dividers, a read marker, back-pagination, and a stream of arrivals,
    /// reaction re-tallies, and edits that exercise the drain and the anchor.
    /// The newest rows show the MATRIX-86 surfaces: a failed send, an HTML
    /// body, a reply, and an image. `-TimelineFixtureReply` opens the
    /// composer's reply preview at launch.
    ///
    /// MATRIX-298: `-TimelineFixtureBanner`, `-TimelineFixtureBannerDM`, and
    /// `-TimelineFixturePicker` show the in-app banner over the timeline
    /// (`InAppMessageFixture`). `-TimelineFixtureKeyboard` opens the
    /// keyboard, `-TimelineFixtureSettings` opens Settings over the timeline,
    /// and `-TimelineFixtureViewer` opens the media viewer.
    /// `-TimelineFixtureNotifications refused` gives Settings a
    /// `NotificationStatus` by its name (MATRIX-299).
    ///
    /// MATRIX-301: `-TimelineFixtureScrolled` scrolls away from the newest end,
    /// `-TimelineFixtureText` and `-TimelineFixtureAttachments` fill the
    /// composer, and `-TimelineFixtureStill` stops the scripted stream.
    /// `-TimelineFixtureComposerSteps` changes the composer's height every two
    /// seconds (`TimelineFixtureComposerSteps`), for a screen recording.
    struct TimelineFixtureScreen: View {
        @State private var feed = TimelineFixtureFeed(opensReply: Self.isLaunched("-TimelineFixtureReply"))
        @State private var composer = ComposerModel()
        @State private var focusRequest = Self.isLaunched("-TimelineFixtureKeyboard") ? 1 : 0
        @State private var showsSettings = false
        @State private var viewerItem: MediaViewerItem?

        private static var notifications: NotificationStatus? {
            let name = UserDefaults.standard.string(forKey: "TimelineFixtureNotifications")
            return NotificationStatus.allCases.first { name == "\($0)" }
        }

        private static func isLaunched(_ argument: String) -> Bool {
            ProcessInfo.processInfo.arguments.contains(argument)
        }

        var body: some View {
            NavigationStack {
                TimelineFixtureConversation(feed: feed, focusRequest: focusRequest, composer: composer)
                    .inAppMessages(on: .chat(.room("!fixture")))
                    .navigationTitle("Timeline fixture")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .sheet(isPresented: $showsSettings) { SettingsView(fixtureNotifications: Self.notifications) }
            .fullScreenCover(item: $viewerItem) { MediaViewerScreen(item: $0) }
            .modifier(InAppMessageReportedChat(chat: .room("!fixture")))
            .modifier(InAppMessageFixture(prefix: "-TimelineFixture"))
            .task {
                if !Self.isLaunched("-TimelineFixtureStill") { await feed.run() }
            }
            .task {
                if Self.isLaunched("-TimelineFixtureScrolled") {
                    // "-TimelineFixtureScrolled 10" scrolls to item 10.
                    let item = UserDefaults.standard.integer(forKey: "TimelineFixtureScrolled")
                    feed.focusedItem = item > 0 ? item : 24
                }
                await fillComposer()
            }
            .task { await showCover() }
        }

        private func fillComposer() async {
            if Self.isLaunched("-TimelineFixtureText") {
                composer.text = TimelineFixtureComposerSteps.longText
            }
            if Self.isLaunched("-TimelineFixtureAttachments") {
                await composer.attachments.add(fileURLs: TimelineFixtureComposerSteps.files())
            }
            if Self.isLaunched("-TimelineFixtureComposerSteps") {
                await TimelineFixtureComposerSteps.run(composer: composer, feed: feed) { focusRequest += 1 }
            }
        }

        private func showCover() async {
            showsSettings = Self.isLaunched("-TimelineFixtureSettings")
            if Self.isLaunched("-TimelineFixtureViewer") {
                viewerItem = try? await TimelineFixtureMediaLoader().download(TimelineFixtureMediaLoader.image)
            }
        }
    }

    /// The changes of the composer's height that must not move the messages
    /// (MATRIX-301): the keyboard, a taller field, a reply bar, attachments,
    /// and back.
    @MainActor
    enum TimelineFixtureComposerSteps {
        static let longText = "The train leaves at 18:04 from platform 7, so we meet at the north entrance ten "
            + "minutes before. Bring the tickets and the blue bag."

        /// An image and a text file.
        static func files() async -> [URL] {
            let notes = FileManager.default.temporaryDirectory.appending(path: "meeting-notes.txt")
            try? Data("Notes".utf8).write(to: notes)
            let image = try? await TimelineFixtureMediaLoader().download(TimelineFixtureMediaLoader.image).url
            return [image, notes].compactMap(\.self)
        }

        static func run(composer: ComposerModel, feed: TimelineFixtureFeed, focus: @escaping () -> Void) async {
            let files = await files()
            let steps: [() -> Void] = [
                focus,
                { composer.text = "One line" },
                { composer.text = longText },
                { feed.openReply() },
                { composer.attachments.add(fileURLs: files) },
                { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) },
                { composer.attachments.attachments.forEach { composer.attachments.remove($0.id) } },
                { feed.cancelReply() },
                { composer.text = "" },
            ]
            for step in steps {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                step()
            }
        }
    }

    /// Reports the open chat, as the navigation shell does.
    private struct InAppMessageReportedChat: ViewModifier {
        let chat: ChatSelection

        @Environment(\.inAppMessageScene) private var scene

        func body(content: Content) -> some View {
            content.onAppear { scene?.showChat(chat) }
        }
    }
#endif
