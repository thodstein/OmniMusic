-- OmniMusic shared SQLite schema, migration 0005 (0.3.0 podcast episode state).
-- Append-only, non-destructive. Never stores episode audio stream URLs.

-- Per-episode local state: resume position, listened flag and downloaded file path.
CREATE TABLE IF NOT EXISTS podcast_episode_state (
    feed_url TEXT NOT NULL,
    episode_id TEXT NOT NULL,
    position_ms INTEGER NOT NULL DEFAULT 0 CHECK (position_ms >= 0),
    played INTEGER NOT NULL DEFAULT 0 CHECK (played IN (0, 1)),
    downloaded_path TEXT,
    updated_at_ms INTEGER NOT NULL,
    PRIMARY KEY (feed_url, episode_id)
);

CREATE INDEX IF NOT EXISTS idx_podcast_episode_state_played
    ON podcast_episode_state(feed_url, played);
