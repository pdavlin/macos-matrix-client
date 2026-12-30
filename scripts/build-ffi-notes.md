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

Do not build from `main` of `matrix-rust-sdk` — that floats. Build from the
exact commit, with the toolchain in "Prerequisites". Then the patch and the
toolchain are the only differences from the upstream artifact.

## Prerequisites

From `matrix-rust-sdk/bindings/apple/README.md`:

- Rust 1.101.0 via rustup. `Cargo.toml` declares `rust-version = "1.93"`, and
  the repo has no `rust-toolchain.toml`. Upstream built 26.11.11 with rustc
  1.99.1 and the Xcode 27.2 SDK. Round's `sdk-26.11.11-round.1` used rustc
  1.101.0 and the Xcode 27.3 SDK. Use the same toolchain again for a new build
  of the same base, or record the new one in the release notes and the
  contract row. Nightly is necessary only for Tier 3 targets such as watchOS,
  which Round does not use.
- Rust from rustup, not from Homebrew: Homebrew's Rust has no iOS targets. To
  keep it apart from the system, set `RUSTUP_HOME` and `CARGO_HOME` to a build
  folder.
- The toolchain and the Apple Rust targets:
  ```
  rustup toolchain install 1.101.0
  rustup target add --toolchain 1.101.0 aarch64-apple-darwin x86_64-apple-darwin \
    aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
  rustup run 1.101.0 rustc --version
  ```
- The build task runs `rustup run stable cargo …` (two lines of
  `xtask/src/swift.rs`), so `rustup default` and `RUSTUP_TOOLCHAIN` do not set
  its toolchain. In the checkout, after `git am`, change these lines to the
  pinned version:
  ```
  sed -i '' 's/rustup run stable/rustup run 1.101.0/' xtask/src/swift.rs
  git diff --stat   # only xtask/src/swift.rs
  ```
  xtask is a build tool, so this change is not in the XCFramework. Do not
  commit it. The `sdk-26.11.11-round.1` build did not use this step: its
  `stable` was 1.101.0 at that time. Nobody has tried the step yet.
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

Do the steps in this order. The push comes last.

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
   gh release create <tag> MatrixSDKFFI.xcframework.zip --latest=false --target <current origin/main> --title <title> --notes <notes>
   ```
   GitHub refuses a `--target` that is not on the remote, and the commit that
   names the tag is not pushed yet. So the tag points at the current
   `origin/main`, the parent commit, which has no `Vendor/` folder. This is
   expected: SwiftPM uses only the file URL and the checksum, not the tagged
   commit. Do not move the tag.
5. Check the uploaded file. The SHA-256 must be equal to the checksum in
   `Package.swift`:
   ```
   curl -sL https://github.com/pdavlin/macos-matrix-client/releases/download/<tag>/MatrixSDKFFI.xcframework.zip | shasum -a 256
   ```
6. Resolve the package with an empty SwiftPM cache, so that SwiftPM downloads
   the file:
   ```
   tmp="$(mktemp -d)"
   swift package --package-path MactrixLibrary --cache-path "$tmp/cache" --scratch-path "$tmp/scratch" resolve
   xcodebuild -resolvePackageDependencies -project Mactrix.xcodeproj -scheme Mactrix \
     -clonedSourcePackagesDirPath "$tmp/xcode" -packageCachePath "$tmp/xcode-cache" -disablePackageRepositoryCache
   ```
7. If the generated Swift changed, copy it to `Sources/MatrixRustSDK/` and run
   `scripts/refresh-ffi-docs.sh`.
8. Add a dated entry to `docs/PROJECT_CONTRACT.md` §11.
9. Push the commit.

To test a build before the upload, put `MatrixSDKFFI.xcframework` in the package
folder and change the binary target to `path: "MatrixSDKFFI.xcframework"`. Do
not commit this.

## Back to the upstream package

When an upstream release has the fix, do all of these steps in one SDK story.
Keep the release files: old commits need them.

1. `MactrixLibrary/Package.swift`: put back
   `.package(url: "https://github.com/matrix-org/matrix-rust-components-swift", exact: "<version>")`.
2. `Mactrix.xcodeproj`: change the package reference `342C624C2EB4DDE600E2426A`
   from `XCLocalSwiftPackageReference` to `XCRemoteSwiftPackageReference` with
   that `repositoryURL` and `requirement = { kind = exactVersion; version = <version>; }`.
   Change the two `package =` lines that refer to it.
3. Remove `Vendor/matrix-rust-components-swift`.
4. Resolve again (`xcodebuild -resolvePackageDependencies` and
   `swift package resolve` in each package), so that the three `Package.resolved`
   files have a `matrix-rust-components-swift` pin with the version and the
   revision: `Mactrix.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/`,
   `MactrixLibrary/`, and `spike/TimelineSpike/`.
5. Run `scripts/refresh-ffi-docs.sh`. With no `Vendor/` package, it reads the
   SPM checkout under `build/DerivedData/SourcePackages/checkouts/`.
6. `CLAUDE.md`: hard rule 5 (the fallback for a signature that is not in
   `docs/ffi/`) and hard rule 6 (the pin). Also `.claude/skills/ffi-lookup/SKILL.md`
   step 4.
7. `docs/ffi/README.md`: the source of the files, the version and the revision.
8. `THIRD_PARTY_NOTICES.md`, `README.md`, and `docs/STATUS.md`: the version, and
   no patch.
9. `.swiftlint.yml` and `.swiftformat`: remove the `Vendor` excludes if no other
   folder is in `Vendor/`.
10. Add a dated entry to `docs/PROJECT_CONTRACT.md` §11.
