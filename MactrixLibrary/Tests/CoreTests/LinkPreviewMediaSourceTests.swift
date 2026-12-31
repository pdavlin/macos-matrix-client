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
        #expect(throws: LinkPreviewImageLoadFailure.refusedSource) {
            try image.mediaSource()
        }
        #expect(LinkPreviewImageLoadFailure.refusedSource.isPermanent)
    }

    /// MATRIX-341: a fetched preview's image is a file on this device. It
    /// is no media of the homeserver, and its read fails for good when the
    /// file is gone.
    @Test func aFetchedImageIsALocalFileAndNoMediaSource() async throws {
        let file = FileManager.default.temporaryDirectory.appending(component: "LinkPreviewMediaSourceTests-\(UUID().uuidString).jpg")
        let image = LinkPreviewImage(source: .file(file), width: 300, height: 150)
        #expect(image.localFile == file)
        #expect(!image.isEncrypted)
        #expect(image.key == file.path(percentEncoded: false))
        #expect(throws: LinkPreviewImageLoadFailure.refusedSource) {
            try image.mediaSource()
        }
        await #expect(throws: LinkPreviewImageLoadFailure.undecodable) {
            try await LinkPreviewImage.readLocalFile(file)
        }
        try Data("bytes".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try await LinkPreviewImage.readLocalFile(file) == Data("bytes".utf8))
    }

    // MARK: Load failures

    /// No such media, no access, too large: the image box goes for good.
    @Test func aDefinitiveMatrixErrorIsPermanent() {
        for code in ["M_NOT_FOUND", "M_FORBIDDEN", "M_TOO_LARGE"] {
            let error = ClientError.MatrixApi(kind: .unknown, code: code, msg: "no", details: nil)
            let failure = LinkPreviewImage.loadFailure(for: error)
            #expect(failure == .homeserver(errcode: code))
            #expect(LinkPreviewImageLoadFailure.isPermanent(failure))
        }
    }

    /// A rate limit, a server error, no network, a timeout: the box stays,
    /// and the cell loads again when it next appears.
    @Test func anyOtherErrorIsTransient() {
        let errors: [any Error] = [
            ClientError.MatrixApi(kind: .limitExceeded(retryAfterMs: nil), code: "M_LIMIT_EXCEEDED", msg: "slow", details: nil),
            ClientError.MatrixApi(kind: .unknown, code: "M_UNKNOWN", msg: "server", details: nil),
            ClientError.Generic(msg: "error sending request", details: nil),
            URLError(.notConnectedToInternet),
            URLError(.timedOut),
        ]
        for error in errors {
            let failure = LinkPreviewImage.loadFailure(for: error)
            #expect(failure == .transient)
            #expect(!LinkPreviewImageLoadFailure.isPermanent(failure))
        }
        #expect(!LinkPreviewImageLoadFailure.isPermanent(URLError(.timedOut)))
    }

    @Test func aFailureOfThisTypeIsKept() {
        #expect(LinkPreviewImage.loadFailure(for: LinkPreviewImageLoadFailure.undecodable) == .undecodable)
    }
}
