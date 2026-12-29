-- OmniMusic shared SQLite schema, migration 0003 (Sprint 5-7 follow-up extensions).
-- Append-only, non-destructive. Never stores audio stream URLs.

-- Video clips metadata (local file path or video URL resolved at runtime; no audio streams).
CREATE TABLE IF NOT EXISTS clips (
    id TEXT PRIMARY KEY,
    track_id TEXT,
    title TEXT NOT NULL,
    source_path TEXT,
    video_url TEXT,
    start_ms INTEGER NOT NULL DEFAULT 0 CHECK (start_ms >= 0),
    end_ms INTEGER CHECK (end_ms IS NULL OR end_ms >= start_ms),
    cover_url TEXT,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_clips_track ON clips(track_id, created_at_ms DESC);

-- Per-track feature analysis audit (kept alongside track_features for incremental rescans).
CREATE INDEX IF NOT EXISTS idx_track_features_analyzed ON track_features(analyzed_at_ms);

-- Sync peer security metadata (public certificate fingerprint / pairing state; never secrets).
CREATE INDEX IF NOT EXISTS idx_sync_peers_last_sync ON sync_peers(last_sync_at_ms DESC);

-- Import jobs linked to created playlists for traceable import history.
CREATE INDEX IF NOT EXISTS idx_import_jobs_created ON import_jobs(created_at_ms DESC);
