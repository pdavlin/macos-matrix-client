# round-ingest (MATRIX-329)

A small Go service on davlin-matrix. It receives Round's usage events
(MATRIX-330) and in-app feedback (MATRIX-331), stores them in the
`round_analytics` Postgres database, and makes a Plane issue for each
feedback.

## On the box

| What | Where |
| --- | --- |
| Binary | `/usr/local/bin/round-ingest` |
| Unit | `/etc/systemd/system/round-ingest.service` (copy: `round-ingest.service`) |
| Env file | `/etc/round-ingest/env`, root:round-ingest 0640 (template: `env.example`) |
| System user | `round-ingest` (no login, no home) |
| Listen | `127.0.0.1:8090` only |
| Database | `round_analytics` on 127.0.0.1:5432, owned by the role `round-ingest`, peer auth over the Unix socket (no password) |
| Screenshots | `/var/lib/round-ingest/screenshots/<feedback id>.png` (at start, the service removes `.upload-*` temp files there that are older than 1 h) |
| nginx | `location /round/` in `/etc/nginx/sites-available/matrix-front` (copy: `matrix-front.nginx`); the file before the change is `/etc/nginx/matrix-front.bak-2026-12-29-matrix-329` |
| Logs | `journalctl -u round-ingest` (JSON lines) |

The database is not in the standby backup (`infra/standby/`) yet.

## API

Base URL: the homeserver URL plus `/round/v1/`, today
`https://davlin-matrix.exe.xyz/round/v1/`.

Auth on every call except health: `Authorization: Bearer <token>`, where the
token is a Matrix OpenID token (`Client.requestOpenidToken()`). The service
checks it with Synapse
(`GET /_matrix/federation/v1/openid/userinfo`) and keeps a good token for at
most 10 minutes. Only the MXIDs in `ALLOWED_USERS` may post. The stored user
is the `sub` that Synapse gives, never a value from the body.

| Status | Meaning |
| --- | --- |
| 401 | no token, a token longer than 256 chars, or Synapse does not know the token (get a new one) |
| 403 | the user is not in `ALLOWED_USERS` |
| 503 | Synapse did not answer the token check (try again later; do not get a new token) |

| 408 | the body did not arrive in full (a timeout or an abort): send the same body again |

Error bodies are `{"error": "<code>", "message": "..."}`. A 400 for an event
also has `event_index` and `event_id`. A 400 means a bad shape only: the same
body gets the same 400, so the app can drop it.

Accepted risk: a Matrix OpenID token has no audience. A party that gets one
of Patrick's OpenID tokens (a widget or an integration manager) can use it
here until it expires (about 1 h).

### `GET /round/v1/health`

200 `{"ok":true}`, or 503 `{"ok":false}` if the database does not answer.

### `POST /round/v1/events`

Body at most 2 MiB (2,097,152 bytes) and 1000 events:

```json
{"device_id": "...", "platform": "mac", "app_version": "1.0", "build": "165",
 "os_version": "27.2", "events": [
   {"id": "<uuid>", "ts": 1767000000000, "session_id": "<uuid>", "name": "room.open",
    "props": {"room_id": "!x:davlin.io", "source": "sidebar", "load_ms": 120}}]}
```

Rules (a "char" is one Unicode code point, not a UTF-8 byte or a UTF-16 unit):

- `platform`: `mac` or `ios`. `device_id`, `app_version`, `build`,
  `os_version`: 1 to 64 chars.
- `id`, `session_id`: UUIDs (any case; stored in lower case).
- `ts`: an integer of unix milliseconds, from 2020-01-01 to 2100-01-01.
- `name`: `^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$`, at most 64 chars.
- `props`: a flat object, at most 64 keys. A key matches `^[a-z][a-z0-9_]*$`
  and is at most 64 chars. A value is a string (at most 256 chars, no NUL), a
  number, a bool, or null. No objects or arrays. Missing or null `props` is
  `{}`.
- Unknown fields are ignored.

200 `{"accepted": n, "duplicates": m}`. An `id` that is already stored (also a
repeat inside the batch) is a duplicate, not an error. 400 refuses the whole
batch and names the first bad event. 413 if the body is too big.

### `POST /round/v1/feedback`

Body at most 12 MiB. The upload may take up to `FEEDBACK_READ_TIMEOUT`
(default 10 minutes); other requests have 2 minutes.

```json
{"id": "<uuid>", "ts": 1767000000000, "device_id": "...", "platform": "ios",
 "app_version": "...", "build": "...", "os_version": "...",
 "text": "1..10000 chars", "context": {"screen": "timeline"},
 "recent_events": [],
 "screenshot_png_base64": "<optional>"}
```

- `text`: 1 to 10000 chars, not only white space.
- `context`: the same rules as `props`.
- `recent_events`: at most 200 events, the same shape as above. They are
  stored in the feedback row only, not in `events`.
- `screenshot_png_base64`: optional, standard base64 of a PNG of at most
  8 MiB (8,388,608 bytes) decoded.

Replies:

- 201 `{"issue": "MATRIX-NNN"}`: the Plane issue exists.
- 202 `{"queued": true}`: stored, Plane did not answer (or the key is not
  installed). The service retries: 1 min, doubled each time, at most 1 h, and
  all pending rows at each start.
- 202 `{"queued": false}`: stored only, because `PLANE_USERS` leaves this
  user out (the dev account). An empty `PLANE_USERS` sends no feedback to
  Plane.
- 409: another user already used this `id`.

A repeat `id` gives the reply for the current state of the stored row (202,
then 201 once the issue exists) and never makes a second issue. The
screenshot file gets its name only after the row is stored, so a refused or
failed post replaces no file.

Content rule (Patrick, 2026-12-29): metadata only. No message bodies, no
search text, no display names, no tokens or keys. IDs, enumerated values,
counts, lengths, and timings are allowed. The feedback `text` is the only
free text. The service checks the shape, not the meaning: the app must keep
this rule.

## The Plane issue

`POST <PLANE_BASE_URL>/workspaces/<ws>/projects/<id>/issues/` with
`X-API-Key` and `User-Agent: curl/8`, body `name`, `description_html`,
`state` (Todo), `labels` (`feedback`), `external_id` (the feedback id) and
`external_source` (`round-ingest`).

- `name`: `Feedback (<platform>): ` and the first line of the text that is
  not blank, cut at 80 chars.
- `description_html`: the text (HTML-escaped), the platform, version, build,
  OS, device, user, time, the context as a list, the screenshot path on the
  box, and `recent events: N, in round_analytics.feedback id <id>`. The
  recent events themselves are not in Plane.
- A 2xx with an issue `id` marks the row done (`MATRIX-<sequence_id>`, or
  the issue UUID if there is no `sequence_id`). A 2xx with no `id`, a 3xx (not
  followed), or any other status is a failure that retries.
- A repeat create for the same `external_id` and `external_source` gets 409
  `{"error": "Issue with the same external id and external source already
  exists", "id": "<uuid>"}`. The service then reads that issue (the `id` must
  be a UUID) and marks the row done, so a crash between the create and the
  database update makes no second ticket. The orchestrator verified the 201
  (with `external_id` echoed) and this 409 on the real Plane on 2026-12-29.
- The service does not upload the screenshot to Plane.

## Build and install

Build on the Mac (a static binary, no Go needed on the box):

```sh
cd infra/round-ingest
go test ./...
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -o /tmp/round-ingest .
```

First install on the box (as root):

```sh
useradd --system --no-create-home --shell /usr/sbin/nologin round-ingest
sudo -u postgres psql -c 'CREATE ROLE "round-ingest" LOGIN'
sudo -u postgres psql -c 'CREATE DATABASE round_analytics OWNER "round-ingest"'
sudo -u postgres psql -c 'REVOKE CONNECT, TEMPORARY ON DATABASE round_analytics FROM PUBLIC'
install -d -m 0750 -o root -g round-ingest /etc/round-ingest
install -m 0640 -o root -g round-ingest env.example /etc/round-ingest/env   # then edit the values
install -m 0755 /tmp/round-ingest /usr/local/bin/round-ingest
install -m 0644 round-ingest.service /etc/systemd/system/round-ingest.service
systemctl daemon-reload && systemctl enable --now round-ingest
curl -s http://127.0.0.1:8090/round/v1/health
```

The service applies `migrations/*.sql` at start (table `schema_migrations`).
Add a new numbered file for a schema change; do not edit one that has run.

Update: `scripts/deploy.sh` (in this folder) tests, builds, copies (to a
private `mktemp -d` directory on the box), installs, and restarts.

The Postgres store test (`TestPostgresStore`) needs an empty database, and CI
skips it. Without `ROUND_INGEST_TEST_DATABASE_URL` the test is skipped and the
rest use an in-memory store. To run it on the box (as root):

```sh
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go test -c -o round-ingest.test .   # on the Mac, then copy it over
sudo -u postgres psql -c 'CREATE DATABASE round_ingest_test OWNER "round-ingest"'
sudo -u round-ingest env ROUND_INGEST_TEST_DATABASE_URL='postgres:///round_ingest_test?host=/var/run/postgresql&user=round-ingest' \
    ./round-ingest.test -test.run TestPostgresStore -test.v
sudo -u postgres psql -c 'DROP DATABASE round_ingest_test'
```

## Useful queries

```sql
-- the last day, by event name
SELECT name, count(*) FROM events WHERE ts > now() - interval '1 day' GROUP BY 1 ORDER BY 2 DESC;
-- feedback that has no issue yet
SELECT id, user_id, plane_attempts, last_error, next_attempt_at FROM feedback WHERE plane_issue IS NULL;
-- leave out the dev account
SELECT count(*) FROM events WHERE user_id = '@patrick:davlin.io';
```

Run them with `sudo -u round-ingest psql round_analytics`.

Retention: at start and then once a day, the service deletes events received
more than 400 days ago (by `received_at`, the server's clock, not the client
`ts`). For feedback rows of that age it sets `recent_events` to `[]`, and
keeps the text, the screenshot path, and the issue link.
