# From-source build path: matrix-rust-components-swift XCFramework

Round builds its own XCFramework since MATRIX-335, because it needs a patch
that is not in the upstream SDK (MATRIX-328). The build needs a Mac with Xcode.
CI does not run it: CI downloads the release file that
`Vendor/matrix-rust-components-swift/Package.swift` names.

Current base (set in MATRIX-211): `matrix-rust-components-swift` version
`26.11.11`, which corresponds to `matrix-rust-sdk` commit
`5e0a2b834cb81195fba12e8dec93ca9acf816ab1` on `main`.

Current patch: `docs/upstream/matrix-rust-sdk-unthreaded-receipt/fix.patch`.

## What builds what

`matrix-rust-components-swift` does not contain Rust source. Each tagged
release is produced by checking out `matrix-rust-sdk` at a specific commit
and running its Swift-bindings build task, then copying the generated
XCFramework and Swift sources into the components repo. The build logic and
tooling live in `matrix-rust-sdk`, at `bindings/apple/`.

Reference: `matrix-rust-components-swift` at tag `26.11.11`, file
`Tools/Release/Sources/Release.swift` (the maintainers' own release script)
runs, inside a checkout of `matrix-rust-sdk`:

```
unset SDKROOT && cargo xtask swift build-framework --release --macos-deployment-target=12.0
```

## Repo and commit to clone

Clone `matrix-rust-sdk` and check out the exact commit recorded in the
pinned components-swift tag's bump commit message:

```
git clone https://github.com/matrix-org/matrix-rust-sdk
cd matrix-rust-sdk
git checkout 5e0a2b834cb81195fba12e8dec93ca9acf816ab1
git am <round>/docs/upstream/matrix-rust-sdk-unthreaded-receipt/fix.patch
```

Do not build from `main` of `matrix-rust-sdk` — that floats. Building from
the exact commit is what makes the patch the only difference from the upstream
artifact.

## Prerequisites

From `matrix-rust-sdk/bindings/apple/README.md`:

- Rust toolchain via rustup. `Cargo.toml` declares `rust-version = "1.93"`;
  no `rust-toolchain.toml` pin exists in the repo, so CI installs plain
  `stable` (`dtolnay/rust-toolchain@stable`). Match that: install current
  stable, not nightly, for the macOS-only build (nightly is only required
  for Tier 3 targets such as watchOS, which this project does not need).
- Rust from rustup, not from Homebrew: the build task runs `rustup run stable`,
  and Homebrew's Rust has no iOS targets. To keep it apart from the system, set
  `RUSTUP_HOME` and `CARGO_HOME` to a build folder.
- Apple Rust targets:
  ```
  rustup target add aarch64-apple-darwin x86_64-apple-darwin \
    aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
  ```
- `xcodebuild` command-line tool (ships with Xcode).
- `lipo` (ships with Xcode command-line tools).
- `protoc` is not necessary for this commit (MATRIX-335 built without it).
- `uniffi-bindgen` is NOT a separate install. `matrix-rust-sdk`'s
  `Cargo.toml` pins `uniffi`/`uniffi_bindgen` to a git revision
  (`mozilla/uniffi-rs` rev `e5f4821410bea19e71984ea5e06a7bc8b11ed9e5`,
  version `0.31.0`) and `xtask` invokes the bindgen library in-process via
  `uniffi_bindgen::bindings::generate`. Plain `cargo` dependency resolution
  fetches the correct pinned version automatically; nothing to configure by
  hand.

## Build command

With no `--target`, the task builds each platform that Round uses: iOS, the iOS
simulator, and macOS.

```
cd matrix-rust-sdk
unset SDKROOT
cargo xtask swift build-framework --release --macos-deployment-target=12.0
```

`unset SDKROOT` matches the maintainers' own release script — an inherited
`SDKROOT` from an active Xcode build environment can prevent the task from
building anything other than the macOS host target.

Output lands at `matrix-rust-sdk/bindings/apple/generated/`:

- `MatrixSDKFFI.xcframework` — the artifact to inspect for a `macos-arm64`
  (or `macos-arm64_x86_64`) `LibraryIdentifier`, same check as S-02 step 4.
- `swift/` — generated Swift sources, which the release process rsyncs into
  `matrix-rust-components-swift/Sources/MatrixRustSDK/`.

Do not set `CARGO_TARGET_DIR`: the last step of the task copies a file into
`target/` and fails if that folder is not there. The XCFramework is already
complete at that point.

The build of the five targets took 25 minutes on this Mac (2026-12-29, Rust
1.101.0, Xcode 27.3).

## Checks

- `swift/` must be the same as `Vendor/matrix-rust-components-swift/Sources/MatrixRustSDK/`
  when the patch does not change the FFI (`diff -r`).
- `Info.plist` of the XCFramework must have `ios-arm64`,
  `ios-arm64_x86_64-simulator`, and `macos-arm64_x86_64`.

## Release file

1. Make the zip and its checksum:
   ```
   ditto -c -k --norsrc --noextattr --noacl --keepParent MatrixSDKFFI.xcframework MatrixSDKFFI.xcframework.zip
   swift package compute-checksum MatrixSDKFFI.xcframework.zip
   ```
2. Choose a new tag, `sdk-<version>-round.<n>`. Never upload another file to an
   old tag: old commits need the old file.
3. Put the tag and the checksum in `Vendor/matrix-rust-components-swift/Package.swift`.
4. Upload the zip as a release file of this repository, before the push of the
   commit. If the file is not there, no build can resolve the package:
   ```
   gh release create <tag> MatrixSDKFFI.xcframework.zip --latest=false --target <commit on main> --title <title> --notes <notes>
   ```
5. If the generated Swift changed, copy it to `Sources/MatrixRustSDK/` and run
   `scripts/refresh-ffi-docs.sh`.
6. Add a dated entry to `docs/PROJECT_CONTRACT.md` §11.

To test a build before the upload, put `MatrixSDKFFI.xcframework` in the package
folder and change the binary target to `path: "MatrixSDKFFI.xcframework"`. Do
not commit this.

## Back to the upstream package

When an upstream release has the fix, change `MactrixLibrary/Package.swift` and
the package reference in `Mactrix.xcodeproj` to the exact upstream version, and
delete `Vendor/matrix-rust-components-swift`. Keep the release files.
