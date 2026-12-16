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
    struct TimelineFixtureScreen: View {
        @State private var feed = TimelineFixtureFeed(opensReply: Self.isLaunched("-TimelineFixtureReply"))
        @State private var showsSettings = false
        @State private var viewerItem: MediaViewerItem?

        private static func isLaunched(_ argument: String) -> Bool {
            ProcessInfo.processInfo.arguments.contains(argument)
        }

        var body: some View {
            NavigationStack {
                TimelineFixtureConversation(feed: feed, focusRequest: Self.isLaunched("-TimelineFixtureKeyboard") ? 1 : 0)
                    .inAppMessages(on: .chat(.room("!fixture")))
                    .navigationTitle("Timeline fixture")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .sheet(isPresented: $showsSettings) { SettingsView() }
            .fullScreenCover(item: $viewerItem) { MediaViewerScreen(item: $0) }
            .modifier(InAppMessageReportedChat(chat: .room("!fixture")))
            .modifier(InAppMessageFixture(prefix: "-TimelineFixture"))
            .task { await feed.run() }
            .task { await showCover() }
        }

        private func showCover() async {
            showsSettings = Self.isLaunched("-TimelineFixtureSettings")
            if Self.isLaunched("-TimelineFixtureViewer") {
                viewerItem = try? await TimelineFixtureMediaLoader().download(TimelineFixtureMediaLoader.image)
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
