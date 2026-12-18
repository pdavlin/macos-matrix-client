# E-APP-05 — iOS/iPadOS Port (PRD)

| | |
|---|---|
| **Epic** | E-APP-05 (Plane MATRIX-31) |
| **Contract basis** | §11 amendment 2026-10-27: iOS/iPadOS as a secondary target, fenced to M1 parity plus push. No trade named (Patrick's decision); the iOS phases run before M2. |
| **Stories** | MATRIX-80 … MATRIX-92 |
| **Status** | Approved 2026-10-27 — Patrick: "build everything as described". 2026-11-09: P1 to P4 code merged (MATRIX-80 to 89, 94, 96, 98, 102, 104, 132). Blocked on MATRIX-92 (developer account), then 90 (Sygnal) and 91 (TestFlight). No device test has run |

## 1. Goal

Replace Beeper Mobile on Patrick's phone with this app. The phone gets the M1
read path, text send, replies, media view, and background notifications. Every
M2/M3 feature stays Mac-first and reaches iOS only by a later §11 row.

Stopgap until TestFlight builds arrive: Element X against davlin.io.

## 2. Decided foundations (do not relitigate)

- **Fence:** M1 parity plus push. Nothing else on iOS without a §11 row.
- **Shared code:** one `MactrixLibrary` for both platforms. Platform-specific
  code lives only in the scroll container, the composer text view, and the
  app shells.
- **iOS timeline (2026-10-27 §11):** `UICollectionView` with
  `UIHostingConfiguration` cells inside `UIViewRepresentable`. It reuses the
  MATRIX-15 methodology: pre-measured heights, measured-delta prepend
  compensation, height fingerprints (MATRIX-63).
- **Glass rule:** navigation layer only, iOS included. The timeline is opaque.
- **Push:** own Sygnal on davlin-matrix with an APNs key for the iOS bundle id.
  A Notification Service Extension decrypts with the SDK. Release builds
  register the pusher app id `io.davlin.matrixclient.ios` (production APNs),
  Debug builds `io.davlin.matrixclient.ios.dev` (APNs sandbox) (MATRIX-276).

## 3. Current state (measured 2026-10-27)

| Area | Finding |
|---|---|
| SDK | `matrix-rust-components-swift` 26.04.01 ships `ios-arm64` and `ios-arm64_x86_64-simulator` slices |
| `MactrixLibrary` | `.macOS("26.0")` only. AppKit in 2 of 3 `MessageFormatting` files, 8 of 30 `UI` files, 1 `Utils` file |
| Row layer | `TimelineRow`, `TimelineRowMeasurement`, `ScrollAnchorMath` are portable (AppKit only in comments) |
| App models | 21 files, about 2,700 lines in the Mac app target (`MatrixClient`, `LiveTimeline`, listeners, session) |
| AppKit-heavy app files | `ChatTextView` (composer), `TimelineTableView` (container) |
| Keychain | `kSecAttrAccessibleWhenUnlocked`: an NSE cannot read it while locked |
| Notifications | In-process sync loop: no delivery while iOS suspends the app |

## 4. Verified FFI (pinned 26.04.01, `docs/ffi/matrix_sdk_ffi.swift`)

| Symbol | Line |
|---|---|
| `Client.notificationClient(processSetup:) async throws -> NotificationClient` | 1152 |
| `NotificationProcessSetup.multipleProcesses` | 32752 |
| `NotificationClientProtocol.getNotification(roomId:eventId:) async throws -> NotificationStatus` | 6719 |
| `Client.setPusher(identifiers:kind:appDisplayName:deviceDisplayName:profileTag:lang:) async throws` | 1305 |
| `PusherKind` / `PushFormat` / `HttpPusherData` | 34214 / 34154 / 18906 |
| `ClientBuilder.sessionPaths(dataPath:cachePath:) -> ClientBuilder` | 3576 |

## 5. Stories

| Phase | Story | Plane | Depends on |
|---|---|---|---|
| P0 | Apple Developer Program, ids, keys, Element X stopgap (Patrick) | MATRIX-92 | none |
| P1 | MactrixLibrary compiles for iOS | MATRIX-80 | none |
| P1 | Extract app models into a `Core` library | MATRIX-81 | 80 |
| P2 | iOS app target, scripts, CI simulator build | MATRIX-82 | 81 |
| P2 | Login, session restore, verification, recovery | MATRIX-83 | 82 |
| P2 | Room list, navigation, settings | MATRIX-84 | 82 |
| P3 | `UICollectionView` timeline container | MATRIX-85 | 82 |
| P3 | Composer, text send, replies, media view | MATRIX-86 | 85 |
| P3 | Timeline regression gate on iOS | MATRIX-87 | 85 |
| P4 | App Group store, shared keychain group | MATRIX-88 | 83 |
| P4 | Notification Service Extension, pusher | MATRIX-89 | 88, 90 |
| P4 | Sygnal on davlin-matrix (Patrick: APNs key). Done 2026-12-10, see 6b | MATRIX-90 | 92 |
| P5 | TestFlight lane (Patrick: ASC key) | MATRIX-91 | 82, 92 |

## 6. Sequencing

1. MATRIX-80 then 81, strictly in order. Both change shared code, and every
   later story builds on them.
2. MATRIX-82 next. After it lands, 83, 84, and 85 can run in parallel: each
   adds files in its own folder of the synchronized iOS group.
3. 86 and 87 after 85. 88 after 83. 89 after 88 and 90.
4. 90 and 91 wait on Patrick's keys (92).

## 6a. TestFlight lane (MATRIX-91)

- The workflow is `.github/workflows/testflight.yml`. It runs on each push to
  main and on a manual start (workflow_dispatch). A newer push cancels an
  older run. It is separate from `xcode-build.yml`, so a signing or upload
  failure does not make the build-and-test check fail.
- The job decodes the repository secret `ASC_KEY_P8` (base64 of the .p8 file)
  to a file in `$RUNNER_TEMP`, and removes the file at the end. `ASC_KEY_ID`
  and `ASC_ISSUER_ID` are the other two secrets.
- Step 1: `xcodebuild archive` of scheme `MactrixiOS`, Release, for
  `generic/platform=iOS`, with automatic signing, `-allowProvisioningUpdates`,
  and the API key flags.
- Step 2: `xcodebuild -exportArchive` with `ci/ExportOptions-TestFlight.plist`
  (method `app-store-connect`, destination `upload`, team `2BGS8RA3P5`,
  `testFlightInternalTestingOnly`). The export signs for distribution with a
  cloud-managed certificate and uploads the build to App Store Connect.
- The build number (`CURRENT_PROJECT_VERSION`) is the run number plus 100,
  then the run attempt: run 7, attempt 1 gives `107.1`. The marketing
  version stays `1.0`. A rerun gets a new build number.
- The iOS Info.plist sets `ITSAppUsesNonExemptEncryption` to NO, so a build
  does not stop at "Missing Compliance". The app uses only standard
  cryptography (HTTPS, and Olm/Megolm through matrix-rust-sdk), as Element X
  declares.
- Step 3 (MATRIX-281): the group's "Automatic for Xcode Builds" setting
  does not pick up a build that xcodebuild uploads with an API key. The job
  compiles `ci/asc-add-build-to-group.swift` and runs it. The script makes
  its own ES256 token with CryptoKit (`--self-test` checks the token format
  offline). It polls `GET /v1/builds` (filters `app`, `version` = build
  number, `preReleaseVersion.version`) every 30 s, for up to 30 minutes,
  until the processing state is `VALID`. If `usesNonExemptEncryption` is
  unset, it sets the value to false (`PATCH /v1/builds/{id}`). It finds the
  internal group "Core Users" (`GET /v1/betaGroups`) and adds the build
  (`POST /v1/builds/{id}/relationships/betaGroups`, else the group-side
  `POST /v1/betaGroups/{id}/relationships/builds`). The step passes when an
  add returns HTTP 204, when a read back shows the build in the group, or
  when `internalBuildState` (`GET /v1/builds/{id}/buildBetaDetail`) is
  `IN_BETA_TESTING`. A refused add is tried again every 30 s for up to 15
  minutes. The step summary shows the build id, the states, the group's
  `hasAccessToAllBuilds`, and the group result or the API error. If this
  step fails, the job fails, but the upload has already happened.
- First run (build 109.2, 2026-12-09): the build was `VALID` about 2
  minutes after the upload, with `usesNonExemptEncryption` false. "Core
  Users" has `hasAccessToAllBuilds` true. Both add endpoints returned 404
  ("There is no resource of type 'builds'") for the build that the GET had
  just returned.
- The raw xcodebuild logs (`ios-archive.log`, `ios-export.log`) are a run
  artifact named `testflight-logs`.

## 6b. Push gateway operations (MATRIX-90)

Sygnal runs on davlin-matrix. The facts below were checked on 2026-12-10.

- **Software:** Sygnal 0.17.0, installed with pip from the git tag
  `element-hq/sygnal@v0.17.0` (not on PyPI) into `/opt/venvs/sygnal`. The
  system user is `sygnal`. The unit is `/etc/systemd/system/sygnal.service`.
  The config is `/etc/sygnal/sygnal.yaml` (`SYGNAL_CONF`). It listens on
  `127.0.0.1:5000`.
- **Key:** the APNs key file is `/etc/sygnal/apns.p8` (`sygnal:sygnal`, mode
  600). The key ID is `3444Z7J53L` (Sandbox and Production, team scoped). The
  first key `3VV642235F` was Sandbox only and is retired. Never put key
  material in the repo.
- **Apps:** `io.davlin.matrixclient.ios` (platform production, TestFlight and
  App Store) and `io.davlin.matrixclient.ios.dev` (platform sandbox, Debug
  builds, MATRIX-276). Both have type `apns`, team `2BGS8RA3P5`, and topic
  `io.davlin.matrixclient.ios`.
- **Token format:** `convert_device_token_to_hex` is false. The app registers
  the token as hex (`DeviceTokenEncoding.hexString`). The Sygnal default
  base64-decodes it, and APNs answers BadDeviceToken.
- **Badges:** `send_badge_counts` is false. The app sets the badge itself
  (MATRIX-244). A badge-only push then has no payload, and Sygnal drops it.
- **Routing:** exe.dev's HTTPS proxy has one public port. It targets nginx on
  `:8080` (`ssh exe.dev share port davlin-matrix 8080`). The nginx site
  `/etc/nginx/sites-available/matrix-front` sends `/_matrix/push/` to Sygnal
  and everything else to Synapse on `127.0.0.1:8008`. It sets
  `client_max_body_size 50M`, 180 s timeouts, and passes `X-Forwarded-For`,
  `X-Forwarded-Proto`, and `Host`. The default nginx site is removed from
  `sites-enabled`, because it opened `:80`, which exe.dev prefers when it
  picks a port.
- **Hairpin:** `/etc/hosts` ("managed by exe.dev") mapped
  `davlin-matrix.exe.xyz` to the private VM address, so Synapse could not
  reach its own public push URL. The FQDN is removed from that line. Reboot
  durability and backups are MATRIX-282.
- **Smoke 2026-12-10:** with TestFlight Round closed and the phone locked,
  Slack DMs showed Round banners. APNs accepted every push.

Health checks:

- `systemctl status sygnal` and `journalctl -u sygnal` on the VM.
- From the VM, `curl -X POST https://davlin-matrix.exe.xyz/_matrix/push/v1/notify -d '{"notification":{"devices":[]}}'`
  answers 400 "No devices". This proves the public port, nginx, and Sygnal.

Rollback: run `ssh exe.dev share port davlin-matrix 8008`. The proxy then
reaches Synapse directly, and push stops.

## 7. Exit criteria (binary)

- A TestFlight build on Patrick's phone logs in to davlin.io and decrypts.
- A full day of bridged traffic read and answered on the phone without Beeper.
- A locked phone shows a decrypted notification for a bridged DM.
- The Mac app passes its full test suite with unchanged snapshots after P1.

## 8. Out of scope

The fence of 2026-10-27 is M1 parity plus push. The contract §11 row of
2026-11-25 (Patrick's MATRIX-258 decisions on the parity audit,
`docs/research/ios-parity-audit.md`) moves these into scope:

- Threads: the thread chip and the thread screen (MATRIX-245), and the Slack
  reply rule of MATRIX-232 (MATRIX-246).
- Search over all chats and a Low Priority view, as M1 chat list parity
  (MATRIX-247). This is a search for chats, not the M3 message search.
- The inbox state: archived and snoozed chats leave the list, and a merged
  chat is one row (MATRIX-248). Archive, Snooze, and Undo work in the list
  (MATRIX-306).
- The merged timeline and its composer targeting (MATRIX-280, contract §11
  row of 2026-12-09): a merged row opens one timeline of every member room,
  and the composer sends to the member that the Mac's rule picks. This
  replaces the MATRIX-248 rule that a merged row opens its newest member
  room.
- Reaction chips that work, with a quick-reaction row in the context menu
  (MATRIX-249, option A).
- An app icon badge that counts chats, as the Mac Dock badge does
  (MATRIX-244).
- Display parity (MATRIX-254), edit and delete of own messages (MATRIX-252),
  and matrix links that open in the app (MATRIX-257).
- The space and label picker: the Mac rail's choices in a drawer on iPhone
  and a menu on iPad (MATRIX-277, contract §11 row of 2026-12-09).
- Media send (MATRIX-285, contract §11 row of 2026-12-10): paste, an attach
  menu (Photo Library and Files), and drag and drop on iPad, with the Mac's
  chips, caption, gallery, and upload badge. Photos in HEIC go as JPEG.
- Camera capture in the attach menu, a photo or a video (MATRIX-251,
  contract §11 row of 2026-12-18).
- Composer drafts, one for each chat, in the SDK's draft store that the Mac
  uses (MATRIX-253, contract §11 row of 2026-12-18).
- Reply and Mark as Read on a message notification, as on the Mac, also
  when the app is not running (MATRIX-255, contract §11 row of 2026-12-18).

Still out of scope:

- The rest of M2/M3: forwarding, markdown, mentions, the M3 message search,
  the media browser.
- Snooze ends and reminders: only the Mac posts them (MATRIX-256, Patrick
  2026-12-18, after the iOS limits in the contract §11 row of that day).
- Share extension, widgets, Android.

## 9. Risks

| Risk | Mitigation |
|---|---|
| P1 refactor breaks the Mac app | No behavior change allowed; snapshot and unit tests gate the PR |
| Parallel P2/P3 branches conflict in the project file | Synchronized folder groups; one folder per story |
| NSE memory limit (about 24 MB) with the SDK | Event-id-only push format; profile on device before shipping |
| Cross-process store access | `multipleProcesses` setup; never run two full sync services |
| Two UIs for every later feature | The fence: iOS changes only by §11 row |
