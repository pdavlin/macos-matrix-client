# Synapse Migration Plan

| | |
|---|---|
| **Primary host** | exe.dev VM `davlin-matrix` (https://davlin-matrix.exe.xyz/) |
| **Failover / standby host** | davbuntu (Ubuntu 24.04, local homelab) |
| **Server name** | **davlin.io** (decided S-17, contract §11 2026-08-20), delegated via Worker-served `.well-known` pointing at `davlin-matrix.exe.xyz:443`. THE SERVER NAME NEVER CHANGES. |
| **Source of truth** | This file in the repo (`docs/SYNAPSE-MIGRATION-PLAN.md`). Copies on both hosts are convenience copies; re-copy after each edit. |
| **Status** | Deployed 2026-08-20 (S-18). matrix-synapse-py3 1.159.0+noble1 installed via the matrix.org apt repo, Postgres 16.15 backend (`synapse` DB, C collation). Registration disabled; federation left on defaults. No accounts created yet (S-20). |

## Invariants — read before any migration

1. **Never run two Synapse instances for the same server name at the same time.** Not even briefly. Split-brain diverges the event graph and can re-serve consumed E2EE one-time keys.
2. The identity of the server is: the **server name** + the **signing key** (`homeserver.signing.key`). These never change. The hosting is a pointer aimed by `.well-known` delegation on davlin.io.
3. Three things move together or not at all: **Postgres database**, **media store**, **signing key + config**. A restore that is missing or behind on any one of them is a stale restore (see Warnings).

## Standing backups (prerequisite, set up with deployment)

- Nightly `pg_dump` from the primary, shipped to davbuntu.
- Media store rsync from the primary to davbuntu, same cadence.
- `homeserver.yaml`, `homeserver.signing.key`, and bridge/appservice registration files copied to davbuntu on every change.
- Target layout on davbuntu: `/srv/synapse-standby/` — dumps, media, keys, config, dated.

## Bridges (E-HS-03)

Bridges are upstream mautrix appservices on the Synapse host (contract §11, 2026-10-23, MATRIX-69). They are part of the server's state: a restore without them strands every bridged room.

| Item | Location on the primary |
|---|---|
| Binary (pinned, sha256-checked) | `/opt/mautrix-<net>/mautrix-<net>` |
| Config (DB URI, as/hs tokens, crypto pickle key) | `/opt/mautrix-<net>/config.yaml`, mode 0600, owner `mautrix-<net>` |
| Registration (bridge copy) | `/opt/mautrix-<net>/registration.yaml` |
| Registrations loaded by Synapse | `/etc/matrix-synapse/appservices/{doublepuppet,<net>}.yaml`, `root:matrix-synapse` 0640 |
| Synapse include | `/etc/matrix-synapse/conf.d/appservices.yaml` |
| Database | Postgres role + DB `mautrix_<net>` on the Synapse instance |
| Service | systemd `mautrix-<net>.service`, user `mautrix-<net>`, appservice on `127.0.0.1` |

Deployed: Slack (`mautrix-slack` v0.2610.0, port 29335, bot `@slackbot:davlin.io`, puppets `@slack_*`). The shared `doublepuppet` registration serves every bridge.

### Google Chat (MATRIX-72, deployed 2026-11-30)

Upstream state on 2026-11-30: `mautrix/googlechat` is Python only and not archived. The last release is v0.5.2 (2024-07-16). `master` has three later commits (2025-07-16), one of which forces room version 11 for new portals because room v12 breaks mautrix-python. A Go bridgev2 rewrite is on the `megabridge` branch, unreleased, last commit 2025-04-30. Beeper's `bbctl` also runs the PyPI Python package, so the Beeper hybrid on sectional-cache uses the same code.

Synapse 1.165 defaults to room version 12. Because of this, the deploy pins `master` at `c3bea175061de39d537e4280d1ead83acb385b7c`, not the PyPI v0.5.2 release.

| Item | Value |
|---|---|
| Version | `0.5.2+dev.c3bea175` (source tarball, sha256 `fc1df261b686da540913788e890faf67b5a11458ee3c693c4251d8198e1ff363`, kept in `/opt/mautrix-googlechat/src/`) |
| Runtime | Python 3.12 venv `/opt/mautrix-googlechat/venv` (root-owned), resolved deps in `/opt/mautrix-googlechat/requirements.lock`. apt packages `libolm-dev cmake libffi-dev` for `python-olm`. |
| Upstream bug | The package does not declare `async-timeout`, which Python 3.11+ no longer gets through aiohttp. `async-timeout==5.0.1` is installed into the venv by hand. A rebuild needs it too. |
| Config | `/opt/mautrix-googlechat/config.yaml` (0600, `mautrix-googlechat`). Python config format: tokens under `appservice`, double puppet in `bridge.login_shared_secret_map` (same `as_token:` secret as Slack), permissions `davlin.io: user`, `@patrick:davlin.io: admin`. |
| Encryption | `bridge.encryption` allow and default true, require false, appservice false, key sharing on, same verification levels as Slack. mautrix-python has no `self_sign` option. |
| Registration | `/opt/mautrix-googlechat/registration.yaml`, Synapse copy `/etc/matrix-synapse/appservices/googlechat.yaml` (`root:matrix-synapse` 0640), listed in `conf.d/appservices.yaml` |
| Database | Postgres role and DB `mautrix_googlechat` (password auth on 127.0.0.1, like Slack) |
| Service | systemd `mautrix-googlechat.service`, user `mautrix-googlechat`, appservice on `127.0.0.1:29320` |
| Log | text log at `/opt/mautrix-googlechat/logs/bridge.log` (rotating, 10 MB x 10), also in the journal |
| Bot | `@googlechatbot:davlin.io`, puppets `@googlechat_*:davlin.io`, command prefix `!gc` |

Backup coverage is not added yet. It needs the MATRIX-70 steps for `mautrix_googlechat` (dispatch entry, sudoers line, davbuntu loop, `tar-bridges` paths). A restore must also rebuild the venv from the tarball and `requirements.lock`.

**Google Chat login (Patrick, once):**

1. Start a DM with `@googlechatbot:davlin.io` in Round. The bot joins by itself.
2. Open a private Firefox window. Chrome with Device Bound Session Credentials does not work.
3. Log in at `https://chat.google.com`.
4. Open the developer tools (F12), then Storage, then Cookies, then `https://chat.google.com`.
5. Copy the values of `COMPASS`, `SSID`, `SID`, `OSID`, and `HSID`. For `COMPASS`, use the cookie with path `/`.
6. Close the private window within a few minutes, before Google rotates the cookies.
7. Send this to the bot (one line): `login-cookie {"compass": "...", "ssid": "...", "sid": "...", "osid": "...", "hsid": "..."}`
8. The bot redacts the message and replies "Successfully logged in as ...". Recent chats get portals automatically.
9. Use `ping` to check the session and `logout` to end it.

The Beeper hybrid on sectional-cache keeps its own Google session. Until the cutover (MATRIX-74), the same chats show on `@pdav:beeper.com` and on `@patrick:davlin.io`.

### GroupMe (MATRIX-73, deployed 2026-12-01)

Upstream state on 2026-12-01: `https://github.com/beeper/groupme` (AGPL-3.0, not archived) is a Go bridgev2 bridge. The rewrite from the legacy bridge started on 2026-09-18. `main` had 15 commits from 2026-11-13 to 2026-11-30, and open pull requests. There are no tags, no releases, and no CI binaries, and `bbctl` v0.15.0 has no `groupme` bridge type. The README calls it a development bridge. Its live tests used a local binary against a Beeper account. A run on a homeserver that is not Beeper is not in the README, but this deploy starts clean.

The commit in the story, `a080d746`, is not on any branch. It is the legacy bridge (mautrix-go v0.15.0, 2023) with two fixes from 2026-07-22. The deploy does not use it. It uses `main`, which is the bridgev2 code. The data of the Beeper hybrid does not move: GroupMe gets a fresh login on davlin.io.

| Item | Value |
|---|---|
| Version | `0.2.0+dev.38abdb80`, commit `38abdb80e2493bd2da4dd08509a8d74b08fa5e25` on `main` |
| Build | `go build` on the VM with go1.27.1 (from `toolchain` in `go.mod`), `CGO_ENABLED=1`, no build tags. mautrix-go v0.33.1-0.20261124181705-cd9fbdda8ed9 uses goolm, so the binary does not link libolm. |
| Binary | `/opt/mautrix-groupme/mautrix-groupme`, `root` 0755, sha256 `acb8ef99aa3220de68d0700ec828812f7ce8b8d16d0274403ad20c676df7052e` |
| Source | `/opt/mautrix-groupme/src/groupme-38abdb80.tar.gz` (`git archive`), sha256 `80afc6de36d252ec15c33f89619dfdf6eda7038dd35e99cea388fe715d0cf17b`. `go.sum` pins the dependencies. |
| Config | `/opt/mautrix-groupme/config.yaml` (0600, `mautrix-groupme`). bridgev2 format, same values as Slack: permissions `davlin.io: user`, `@patrick:davlin.io: admin`, personal filtering spaces, double puppet secret from the shared `doublepuppet` registration, backfill on (1000 initial, 500 catch-up), same logging. |
| Encryption | allow and default true, require false, appservice false, `self_sign` true, key sharing on, same verification levels as Slack |
| Registration | `/opt/mautrix-groupme/registration.yaml` (0600), Synapse copy `/etc/matrix-synapse/appservices/groupme.yaml` (`root:matrix-synapse` 0640), listed in `conf.d/appservices.yaml` (backup `appservices.yaml.bak-matrix73-20261201T151416Z`) |
| Database | Postgres role and DB `mautrix_groupme` (password auth on 127.0.0.1, `C` collation) |
| Service | systemd `mautrix-groupme.service` (enabled), user `mautrix-groupme`, appservice on `127.0.0.1:29340` |
| Log | JSON log at `/opt/mautrix-groupme/logs/bridge.log`, also in the journal |
| Bot | `@groupmebot:davlin.io`, puppets `@groupme_*:davlin.io`, command prefix `!gm` |

Backup coverage is not added yet. MATRIX-270 adds the MATRIX-70 steps for `mautrix_googlechat`, and the same work applies to `mautrix_groupme`. A restore must also rebuild the binary from the source tarball at the same commit, or keep a copy of the binary.

**GroupMe login (Patrick, once):**

1. Get the GroupMe access token. Use one of these two procedures:
   - Sign in at `https://dev.groupme.com/` and click "Access Token" at the top right. Copy the token.
   - Sign in at `https://web.groupme.com/` in Chrome. Open DevTools, then Application, then Local Storage, then `https://web.groupme.com`. Copy the value of `access_token`.
2. Start a DM with `@groupmebot:davlin.io` in Round. The bot joins by itself.
3. Send this to the bot (one line): `login access-token <token>`
4. The bot redacts the message and logs in. Groups and DMs get portals automatically.
5. Use `list-logins` to check the session and `logout <login ID>` to end it.

Do not use the `web` login: it needs the Beeper webview. The `password` login can need a browser verification step that only the Beeper client shows.

**Backup coverage (MATRIX-70, live 2026-10-23):** the nightly davbuntu run dumps each bridge DB to `dumps/mautrix_<net>-<date>.dump` (forced command `pg-dump-mautrix_<net>`), copies `/opt/mautrix-<net>/{config,registration}.yaml` to `config/<date>/bridges/` (`tar-bridges`), and `tar-config` now includes `appservices/`. Each new bridge needs its own `pg-dump-<db>` entry in `/home/synbackup/bin/dispatch.sh`, a matching exact-command line in `/etc/sudoers.d/synbackup`, its DB name in the davbuntu loop, and its paths in `tar-bridges`. The bridge config holds the crypto pickle key: losing it means resetting bridge encryption and a fresh network login.

**Restore order** (failover step 3 and 4 add these):

1. Restore each `mautrix_<net>` dump into Postgres alongside `synapse` (create the role first).
2. Place `/etc/matrix-synapse/appservices/` and `conf.d/appservices.yaml` with the rest of the Synapse config.
3. Install the same pinned bridge binary, the system user, `/opt/mautrix-<net>/` (config + registration), and the systemd unit.
4. Start Synapse first, then each bridge. Confirm the bot profile resolves and the bridge log has no `ERR` lines.
5. Never run a bridge on two hosts at once: same rule as invariant 1, because both would answer for the same appservice namespace.

## URL previews (MATRIX-191)

Added 2026-11-18. The Mac client reads the title of a Spotify link from `GET /_matrix/client/v1/media/preview_url` (contract §11, 2026-11-18). The server previews `open.spotify.com` only.

| Item | Location on the primary |
|---|---|
| Synapse include | `/etc/matrix-synapse/conf.d/url-preview.yaml` |

The file sets:

- `url_preview_enabled: true`.
- `url_preview_ip_range_blacklist`: the private and reserved IP ranges, `100.64.0.0/10` included, so a preview never reaches the host's own network. Read the file on the primary for the full list.
- `url_preview_url_blacklist` with the netloc pattern `^(?!open\.spotify\.com$)`, so every host other than `open.spotify.com` gets a 403 (`URL blocked by url pattern blocklist entry`).

**Restore:** place `conf.d/url-preview.yaml` with the rest of the Synapse config (failover step 3). Without it, the client shows Spotify URLs in place of titles: nothing breaks. Confirm after the restore: a preview of an `open.spotify.com/track/...` URL gives 200 with `og:title`, and a preview of any other host gives 403.

## Migration: exe.dev → davbuntu (failover)

1. Stop Synapse on the exe.dev primary. If the host is dead, make sure it stays dead (VM stopped or deleted) before step 4.
2. Take a final `pg_dump` and a final media rsync if the primary is still reachable. If not, use the newest standing backup and read the Warnings section first.
3. On davbuntu: restore the dump into Postgres, place the media store, install `homeserver.yaml` + signing key, install Synapse (same major version as the primary ran).
4. Start Synapse on davbuntu. Confirm it serves `/_matrix/client/versions` locally.
5. Repoint ingress: davlin.io `.well-known/matrix/{server,client}` → davbuntu's public endpoint (reverse proxy + TLS on davbuntu must already exist — set up and tested at deployment time, not during an outage).
6. Verify: log in from the Mac client; send/receive in an E2EE room; check federation with one remote server if federation is on.
7. Update the roles table at the top of this file and re-copy it to both hosts.

## Failback: davbuntu → exe.dev

Same procedure in reverse. davbuntu becomes the source, a fresh exe.dev VM the target. Because the server name and signing key are unchanged, remotes and devices notice nothing.

## Leaving exe.dev permanently

Identical to failover; davbuntu (or any future host) simply stays primary. Nothing about the account, E2EE identity, or rooms is tied to exe.dev — that is the entire point of delegation-based naming.

## Warnings

- **Stale restore is the dangerous case.** If the primary died and the newest backup is behind, some events and used one-time keys are lost. Expect some undecryptable messages and possibly device re-verification. Acceptable for personal scale; do not "fix" it by briefly resurrecting the old primary — that is invariant 1.
- Do not migrate during a Synapse version window that requires DB migrations you have not read about. Match versions, migrate, then upgrade.
- The M3 client search index is on the Mac, not the server — no server migration step for it.
