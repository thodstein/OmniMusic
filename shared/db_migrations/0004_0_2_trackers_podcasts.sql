-- OmniMusic shared SQLite schema, migration 0004 (0.2.0 trackers, podcasts, queue indexes).
-- Append-only, non-destructive. Never stores track/episode audio stream URLs.

-- Podcast subscriptions: only feed metadata; episode enclosures are transient and fetched at
-- playback time, never persisted in SQLite.
CREATE TABLE IF NOT EXISTS podcast_subscriptions (
    feed_url TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    author TEXT NOT NULL DEFAULT '',
    artwork_url TEXT,
    description TEXT NOT NULL DEFAULT '',
    subscribed_at_ms INTEGER NOT NULL,
    last_checked_at_ms INTEGER
);

CREATE INDEX IF NOT EXISTS idx_podcast_subscriptions_subscribed
    ON podcast_subscriptions(subscribed_at_ms DESC);

-- Offline action queue lookup for scrobbling/import retries.
CREATE INDEX IF NOT EXISTS idx_offline_queue_action
    ON offline_action_queue(action_type, status, next_attempt_at_ms);
