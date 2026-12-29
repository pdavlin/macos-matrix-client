-- round-ingest schema, version 2 (MATRIX-329 review).
--
-- Retention goes by received_at (the server's clock), so index it on both
-- tables. Only the round-ingest role (the owner) may connect.

CREATE INDEX events_received_at ON events (received_at);
CREATE INDEX feedback_received_at ON feedback (received_at);

DO $$
BEGIN
    EXECUTE format('REVOKE CONNECT, TEMPORARY ON DATABASE %I FROM PUBLIC', current_database());
END
$$;
