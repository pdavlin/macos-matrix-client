@testable import Core
import Foundation
import MatrixRustSDK
import Models
import Testing

/// MATRIX-338: the SDK takes the image of a link preview card as a media
/// source. The parser's JSON for an encrypted image must be a shape that
/// `MediaSource.fromJson` reads, so this test asks the SDK itself.
struct LinkPreviewMediaSourceTests {
    /// An entry as mautrix-go writes it in an encrypted room: `og:image` is
    /// empty and the file is in `beeper:image:encryption`.
    private static let encryptedEvent = """
    {"type": "m.room.message", "content": {"msgtype": "m.text", "body": "https://www.example.org/guide",
      "com.beeper.linkpreviews": [{
        "matched_url": "https://www.example.org/guide",
        "og:title": "A field guide to tide pools",
        "og:image": "",
        "beeper:image:encryption": {
          "url": "mxc://example.org/tidepool",
          "v": "v2",
          "key": {"kty": "oct", "key_ops": ["encrypt", "decrypt"], "alg": "A256CTR",
                  "k": "qcHVMSgYg-71CauWBezXI5qkaRb0LuIy-Wx5kIaHMIA", "ext": true},
          "iv": "X85+XgHN+HEAAAAAAAAAAA",
          "hashes": {"sha256": "5qG4fFnbbVdlAB1Q72JDKwCagV6Dbkx9uds4rSak37c"}
        }
      }]
    }}
    """

    @Test func theSDKReadsAnEncryptedImage() throws {
        let image = try #require(LinkPreviewParser.cards(originalJSON: Self.encryptedEvent, latestEditJSON: nil).first?.image)
        #expect(image.isEncrypted)
        let source = try image.mediaSource()
        #expect(source.url() == "mxc://example.org/tidepool")
        // The SDK's own JSON of the source is the encrypted file.
        let json = try #require(try JSONSerialization.jsonObject(with: Data(source.toJson().utf8)) as? [String: Any])
        #expect((json["file"] as? [String: Any])?["url"] as? String == "mxc://example.org/tidepool")
    }

    @Test func theSDKReadsAPlainImage() throws {
        let image = LinkPreviewImage(source: .plain(mxc: "mxc://example.org/harbor"), width: nil, height: nil)
        #expect(!image.isEncrypted)
        #expect(try image.mediaSource().url() == "mxc://example.org/harbor")
    }

    /// A file the SDK refuses throws, and the card then shows no image.
    @Test func aBrokenFileThrows() {
        let image = LinkPreviewImage(
            source: .encrypted(mxc: "mxc://example.org/x", mediaSourceJSON: "{\"file\": {\"url\": \"mxc://example.org/x\"}}"),
            width: nil,
            height: nil
        )
        #expect(throws: (any Error).self) {
            try image.mediaSource()
        }
    }
}
