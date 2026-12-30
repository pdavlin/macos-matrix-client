// swift-tools-version:5.7
// matrix-rust-components-swift 26.11.11 with Round's patch (MATRIX-335). See README.md.
import PackageDescription
let checksum = "314b46f8f3453cca30fa94d5375666edb4d798aa49f01f3389a5085fcbb373ba"
let tag = "sdk-26.11.11-round.1"
let url = "https://github.com/pdavlin/macos-matrix-client/releases/download/\(tag)/MatrixSDKFFI.xcframework.zip"
let package = Package(
    name: "MatrixRustSDK",
    platforms: [
        .iOS(.v16),
        .macOS(.v12)
    ],
    products: [
        .library(name: "MatrixRustSDK", targets: ["MatrixRustSDK"]),
    ],
    targets: [
        .binaryTarget(name: "MatrixSDKFFI", url: url, checksum: checksum),
        .target(name: "MatrixRustSDK", dependencies: [.target(name: "MatrixSDKFFI")])
    ]
)
