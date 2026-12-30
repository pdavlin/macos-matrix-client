# The Matrix SDK with Round's patch

This package takes the place of `matrix-rust-components-swift` 26.11.11
(MATRIX-335). It is the same SDK, from `matrix-rust-sdk` commit
`5e0a2b834cb81195fba12e8dec93ca9acf816ab1`, with two differences:

- the patch `docs/upstream/matrix-rust-sdk-unthreaded-receipt/fix.patch`
  (MATRIX-328). It fixes the unread count of a room that has a read receipt on
  a thread reply. Nothing is posted upstream.
- the toolchain: rustc 1.101.0 and the Xcode 27.3 SDK. Upstream built 26.11.11
  with rustc 1.99.1 and the Xcode 27.2 SDK.

- `Package.swift`: the upstream manifest, with the URL and the checksum of
  Round's own XCFramework.
- `Sources/MatrixRustSDK/`: the generated Swift files. The patch does not
  change them: they are the same as in 26.11.11.
- The XCFramework is too large for git. It is a release file of this
  repository, with the tag in `Package.swift`. SwiftPM refuses a file with
  another checksum. Do not replace or delete a release file: old commits need
  it. A new build gets a new tag.
- `LICENSE`: Apache-2.0, from upstream.

The folder name is the package identity, so do not rename the folder.

To build the XCFramework again, see `scripts/build-ffi-notes.md`. To go back to
the upstream package, see "Back to the upstream package" there.
