import Foundation
import Models

#if DEBUG
    extension TimelineFixtureFeed {
        /// MATRIX-338: a link with a card and an image, and two links with
        /// a card each, one with no image and one with an encrypted image of
        /// no known size.
        static func linkPreviewEvents(before base: Date) -> [TimelineFixtureEvent] {
            var video = TimelineFixtureEvent(
                sender: "@ada:fixture",
                name: "Ada Lovelace",
                date: base - 20,
                body: "Watch this one: https://video.example.com/watch?v=fixture",
                reactionPills: []
            )
            video.linkPreviews = Self.videoCards
            var two = TimelineFixtureEvent(
                sender: "@bob:fixture",
                name: "Bob Kahn",
                date: base - 10,
                body: "Two reads: https://news.example.com/story and https://www.example.org/guide",
                reactionPills: []
            )
            two.linkPreviews = Self.twoCards
            return [two, video]
        }

        static let videoCards = [
            LinkPreviewCard(
                url: URL(string: "https://video.example.com/watch?v=fixture") ?? URL(filePath: "/"),
                siteName: "Example Video",
                title: "How the harbor lights are made",
                summary: "A short film about the glass works by the sea.",
                image: LinkPreviewImage(source: .plain(mxc: "mxc://fixture/video"), width: 1280, height: 720)
            ),
        ]

        static let twoCards = [
            LinkPreviewCard(
                url: URL(string: "https://news.example.com/story") ?? URL(filePath: "/"),
                siteName: "Example News",
                title: "The city opens its new library on the river",
                summary: "Four floors, a roof garden and a reading room that stays open late.",
                image: nil
            ),
            LinkPreviewCard(
                url: URL(string: "https://www.example.org/guide") ?? URL(filePath: "/"),
                siteName: nil,
                title: "A field guide to tide pools",
                summary: nil,
                image: LinkPreviewImage(
                    source: .encrypted(mxc: "mxc://fixture/guide", mediaSourceJSON: "{}"),
                    width: nil,
                    height: nil
                )
            ),
        ]
    }
#endif
