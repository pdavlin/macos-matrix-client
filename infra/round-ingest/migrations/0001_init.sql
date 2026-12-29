-- round-ingest schema, version 1 (MATRIX-329).
--
-- The service applies each file in this folder once, in name order, and
-- records it in schema_migrations. Do not edit a file after it has run on the
-- box: add a new numbered file.

CREATE TABLE events (
    id          uuid PRIMARY KEY,
    user_id     text        NOT NULL,
    device_id   text        NOT NULL,
    platform    text        NOT NULL CHECK (platform IN ('mac', 'ios')),
    app_version text        NOT NULL,
    build       text        NOT NULL,
    os_version  text        NOT NULL,
    session_id  uuid        NOT NULL,
    name        text        NOT NULL,
    ts          timestamptz NOT NULL,
    props       jsonb       NOT NULL DEFAULT '{}'::jsonb,
    received_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX events_user_ts ON events (user_id, ts);
CREATE INDEX events_name_ts ON events (name, ts);

CREATE TABLE feedback (
    id              uuid PRIMARY KEY,
    user_id         text        NOT NULL,
    device_id       text        NOT NULL,
    platform        text        NOT NULL CHECK (platform IN ('mac', 'ios')),
    app_version     text        NOT NULL,
    build           text        NOT NULL,
    os_version      text        NOT NULL,
    ts              timestamptz NOT NULL,
    text            text        NOT NULL,
    context         jsonb       NOT NULL DEFAULT '{}'::jsonb,
    recent_events   jsonb       NOT NULL DEFAULT '[]'::jsonb,
    screenshot_path text,
    -- MATRIX-NNN once the Plane issue exists. NULL means "not sent yet".
    plane_issue     text,
    -- The Plane issue UUID, when the Plane reply gave one.
    plane_issue_id  text,
    plane_attempts  integer     NOT NULL DEFAULT 0,
    last_error      text,
    next_attempt_at timestamptz NOT NULL DEFAULT now(),
    received_at     timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX feedback_pending ON feedback (next_attempt_at) WHERE plane_issue IS NULL;
