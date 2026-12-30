# Vendored FFI Swift interfaces

## What these files are

This directory holds the generated Swift FFI interfaces from
`matrix-rust-components-swift`, the Swift package that wraps
`matrix-rust-sdk`. The Swift package for this app depends on
`matrix-rust-components-swift` through Swift Package Manager. The package is
in this repository, at `Vendor/matrix-rust-components-swift` (MATRIX-335).
These files are a copy of its `Sources/MatrixRustSDK/` directory, taken
byte-exact.

The FFI bindings are large and undertrained in most language models. Per
CLAUDE.md rule 5, no agent may write an SDK call from memory. Read the
files in this directory to get the correct method names, parameter types,
and return types before you write any code that calls the SDK.

## Files

- `matrix_sdk.swift`
- `matrix_sdk_base.swift`
- `matrix_sdk_common.swift`
- `matrix_sdk_contentscanner.swift`
- `matrix_sdk_crypto.swift`
- `matrix_sdk_ffi.swift`
- `matrix_sdk_sqlite.swift`
- `matrix_sdk_ui.swift`
- `ruma_events.swift` (since 26.11.11: the ruma event type enums, such as
  `MessageLikeEventType` and `StateEventType`)

## Pinned SDK version

- Package: `matrix-rust-components-swift`
- Version: `26.11.11` (MATRIX-211)
- Upstream revision: `a4aeb910aee9ea5130ae6cfa9b3cc6b4f912ec2e`
- Upstream `matrix-rust-sdk` commit: `5e0a2b834cb81195fba12e8dec93ca9acf816ab1`
  on `main`

Round's XCFramework has one patch on this commit, and another toolchain. The
patch does not change these files. See `Vendor/matrix-rust-components-swift/README.md`.

## Read-only status

Do not edit files in this directory by hand. They are a copy of generated
code from an external package. If a file here looks wrong or out of date,
run the refresh procedure below. Do not patch a single file to work around
a suspected error; check the real checkout first.

## Refresh procedure

Run this after any bump of the `matrix-rust-components-swift` pin (see
CLAUDE.md rule 6 — pin bumps are their own story):

```
scripts/refresh-ffi-docs.sh
```

The script wipes the `.swift` files in this directory and copies the current
set from `Vendor/matrix-rust-components-swift`, then prints the release tag and
the checksum from its `Package.swift`. If that folder is not there, it uses the
upstream package checkout in DerivedData (it resolves the packages first if the
checkout is missing), then prints the version and the revision from
`Package.resolved`.

After running the script, review the diff.
