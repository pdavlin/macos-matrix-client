# CLAUDE.md — Native macOS Matrix Client

Single-user, Mac-native Matrix client. Hard fork of Mactrix (SwiftUI + matrix-rust-sdk). One account, one self-hosted homeserver, mautrix bridges. Success metric: Beeper and Element Desktop get uninstalled.

The app's name is **Round** (MATRIX-236): the Mac product is `Round.app` with the process name `Round`, and the iOS product is `Round.app` with the display name Round (MATRIX-240). The code keeps the Mactrix names: the targets, schemes, folders, the `Mactrix` and `MactrixiOS` modules, `MactrixLibrary`, and every bundle ID (`io.davlin.matrixclient`…).

## Docs

- `docs/` — `PROJECT_CONTRACT.md` (the source of truth for scope, read it before any planning work), `STATUS.md` (feature set and open work, by issue), and the epic PRDs in `docs/epics/` (active: `E-M2-01-send-path.md` exit checks, `E-APP-05-ios-port.md`).

## Hard rules

1. **Never hand-roll protocol logic.** matrix-rust-sdk owns sync, E2EE, crypto, verification, timeline state. The app is a SwiftUI/AppKit shell over the FFI bindings. If a change starts to implement Matrix semantics, stop and redesign.
2. **Glass on the navigation layer only.** Toolbar, sidebar, sheets, popovers. Never `.glassEffect()` on scrollable content. The timeline is opaque.
3. **The prod account is never used for automated or agent-driven testing.** Use the dev account only. If credentials are ambiguous, stop and ask.
4. **Scope comes from the contract.** Deferred means deferred. Do not add calls, threads, spaces, or multi-account work without a §11 amendment.
5. **Do not guess FFI signatures.** matrix-rust-sdk bindings are undertrained. Read the vendored copies in `docs/ffi/`. If the signature is not there, read the package sources in `Vendor/matrix-rust-components-swift/Sources/MatrixRustSDK/` (MATRIX-335). Never write an SDK call from memory.
6. **Pin discipline.** `matrix-rust-components-swift` is the local package `Vendor/matrix-rust-components-swift`: version 26.11.11 with one patch, and an XCFramework pinned by checksum (MATRIX-335). Do not bump it inside a feature story. SDK bumps are their own story with a changelog review.

## Build and test

```
scripts/build.sh    # xcodebuild build, xcbeautify, non-zero exit on failure
scripts/test.sh     # xcodebuild test incl. snapshot tests
scripts/lint.sh     # SwiftFormat --lint + SwiftLint
```

Each local iOS test run (`test.sh`, `ios-snapshots.sh test`/`record`) makes its own "iPhone 17" simulator, uses it by UDID, and deletes it at the end, also after a failure, Ctrl-C, or SIGTERM, so parallel runs do not stop each other. With `IOS_SIM_DESTINATION` or `CI` set, `test.sh` keeps the shared pick of `ios-sim-destination.sh` (MATRIX-322).

Each script auto-detects `DEVELOPER_DIR` (existing env value, else Xcode.app, else Xcode-beta.app) unless it is already set.

`build.sh` and `test.sh` put the Xcode build data in `build/DerivedData/` inside the checkout (gitignored), not in `~/Library/Developer/Xcode/DerivedData`. Removing a worktree removes its build data. The built app is `build/DerivedData/Build/Products/Debug/Round.app`, and the iOS simulator build is `build/DerivedData/Build/Products/Debug-iphonesimulator/Round.app`. Set `DERIVED_DATA_PATH` to use another folder.

### iOS snapshots

The references are in `MactrixiOSTests/__Snapshots__/`. They hold for one iOS version and device (`SnapshotRuntime` in `MactrixiOSTests/SnapshotTestCase.swift`), which CI must have. On another version these tests skip with a message, and also on a simulator that is not in en_US with a 12-hour clock or that has increased contrast, bold text, or reduced transparency. The scheme and the script set en_US at launch. CI runs the snapshot classes in their own step, "Test iOS snapshots (Simulator)". A wrong picture, a skip, or a missing runtime fails the job.

- Compare: `scripts/ios-snapshots.sh test`. Pictures and logs of a failure: `ios-snapshot-failures/`. The log shows for each picture how many pixels differ.
- After a layout change: `test`, look at each failed picture, then `scripts/ios-snapshots.sh accept ios-snapshot-failures`. This changes only the pictures that differ. Use sample names only, because the repo is public.
- CI fails and this Mac passes: read the pixel counts in the CI log, and get the pictures with `gh run download <run> -n ios-snapshot-failures -D <folder>`. A small difference on glass or text edges is the GPU of CI: change `Tolerance` in `SnapshotTestCase`. Do not accept the CI pictures if this Mac then fails. If only the glass screens differ too much, give them their own tolerance.
- After an Xcode update, or when CI loses the version ("no iPhone 17 with iOS …"): CI prints the versions that it has. Set one of them and its build in `SnapshotRuntime`, get the same build on this Mac (`xcodebuild -downloadPlatform iOS -buildVersion <build>`), run `scripts/ios-snapshots.sh record` (it makes all the pictures again), and look at each changed picture.

## Definition of done (every story)

- Builds clean via `scripts/build.sh`.
- Tests pass, including snapshot tests.
- Manual smoke on the dev account where user-visible.
- No new SwiftLint violations.
- Architectural decisions get a dated entry in the contract §11.

## Conventions

- Swift Package Manager only. No CocoaPods, no Carthage.
- Strong types. No force-unwraps outside tests.
- SwiftFormat + SwiftLint configs are authoritative.
- No trailing whitespace, including whitespace-only lines.
- Snapshot tests are the agent's eyes on the timeline. Add or update snapshots with any layout change.

## TestFlight notes

The "What to Test" text explains the features and fixes that a tester can see. `ci/testflight-notes.swift` makes it from the commit messages (Patrick, 2026-12-31).

- Put a `Tester-Note:` line in the body of each commit that changes what an iOS tester can see. The body can have more than one. A note can continue on the next lines and ends at an empty line.
- Write the note in ASD-STE100 Simplified Technical English: short sentences, active voice, one idea in each sentence. Say what the tester sees and does, not how the code works.
- Do not put a build number, a story number, or a code name in the note. Keep a note below 1000 characters.
- Put `Tester-Note: none` in the first commit of a story that a tester cannot see (tests, refactors, Mac-only changes). Without a `Tester-Note:` line, the notes show the commit subject. Commits that change only `docs/`, `infra/`, `.github/`, or `ci/` need no line.
- A review-fix commit gets its own note only when it changes something that the tester can see after the first note.

## Reference material

- `docs/ffi/` — vendored generated FFI Swift interfaces for the pinned SDK. Read-only. Refresh via `scripts/refresh-ffi-docs.sh` on every SDK bump.
- `docs/skills/` — exported Xcode agent skills (SwiftUI Specialist, What's New in SwiftUI). Read these before Liquid Glass or macOS 26/27 API work.

## Project Management

Stories live in Plane. Coordinates (base URL, workspace/project UUIDs, state map) are in `.plane.local.md` at the repo root — gitignored, read it first. The API key is the `PLANE_API_KEY` env var (set via `.claude/settings.local.json`); pass it as the `X-API-Key` header. Never print or commit the key.

Workflow (orchestrator-only: in multi-agent sessions, ONLY the main session calls the Plane API; subagents never touch Plane or read its key — they report back and the orchestrator updates the board):
- The round-ingest service on davlin-matrix (MATRIX-329, `infra/round-ingest/`) creates Plane issues for in-app feedback, server-side, with its own copy of the key in `/etc/round-ingest/env`. This does not change the rule: agents still never call Plane.
- Stories in Plane are self-contained: the description carries the full story text (all steps, outputs, sequencing, known findings, and the definition of done), not a summary plus a pointer. Update the description when the story's scope or known facts change.
- On starting a story: PATCH the issue to the "In Progress" state AND post a start-of-work comment: who picked it up (which session/agent), the planned approach, and any known blocker.
- On tests green: move to "Review". Move an issue to "Done" once it is merged and verified (delegated by Patrick, 2026-11-11). An issue that waits on Patrick's smoke test or his usability or feature input stays in "Review", assigned to him.
- Assign an issue to Patrick the moment it needs manual work from him — a terminal action, a hardware or account credential, a physical check, or a decision only he can make. Do not wait to be asked and do not just mention it in chat: put his UUID in `assignees` (see `.plane.local.md`) and say in the comment exactly what is needed from him. Unassign when the blocker clears.
- Every move to "Review" must carry a resolution comment on the issue: what was done, key findings/decisions, output artifacts (files, commits), and anything deferred. Post the comment before or with the state change.
- Contract §11 rows are append-only and WILL conflict between concurrent branches. On a PR conflict in docs/PROJECT_CONTRACT.md, rebase onto main and keep all rows, earliest-merged first. Verify the build after any rebase before force-pushing (--force-with-lease only).
- Story flow (Patrick, 2026-12-11). Each role is a separate agent:
  1. Orchestrator: owns features and requirements in Plane, and writes the story.
  2. Implementer: works in its own worktree, passes the gate, commits on its worktree branch rebased on `origin/main`, and stops. It does not push. It reports the commit hash and branch.
  3. Reviewer: a new agent that gets the story text and the diff (`git diff origin/main...<branch>`), not the implementer's summary. It does an adversarial review and reports findings. The orchestrator sends real findings back to the same implementer (SendMessage), and the reviewer checks the fix. Repeat until the review is clean.
  4. Implementer pushes: after a clean review, the orchestrator tells the implementer to rebase, rerun the gate, and push.
  5. Orchestrator deploys the Mac app to /Applications.
  6. Verifier (model sonnet): checks that CI is green, and for iOS changes that the TestFlight build is processed and available to Core Users and that the run's certificate revoke step reported "Revoked". It only reports. A failure goes to a new implementer.
  7. Orchestrator moves the story to "Review", assigned to Patrick when it needs his smoke.
- Work goes to main with no story branches on GitHub and no PRs (Patrick, 2026-11-16). The worktree branch stays local until the push (`git push origin HEAD:main`; on a rejected push: fetch, rebase, rerun the checks, push again). The checks are the gate: `scripts/build.sh`, `swift test --package-path MactrixLibrary`, `swift test --package-path spike/TimelineSpike`, and `scripts/lint.sh`. CI still runs on each push to main: the orchestrator watches it and fixes forward when it fails (CI's compiler is older than this Mac's). Moving a story to "Review" needs the commit on main; put the commit hash in the resolution comment. Usability and feature decisions are Patrick's: ask for his input, but where a sensible default is cheap to change, ship it and record the choice instead of waiting. Never put Claude session links in commits or comments.
- States have per-project UUIDs. If the map in `.plane.local.md` is empty, GET `.../projects/<uuid>/states/` once and record it there.
