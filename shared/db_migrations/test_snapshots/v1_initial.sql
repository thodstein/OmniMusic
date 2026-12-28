-- Snapshot of database after migration 0001.
-- db-migration-test applies migrations > v1 on top of this snapshot.
-- OmniMusic shared SQLite schema, migration 0001.
-- Source of truth for both Flutter (Drift raw executor) and the native Android client (Room/openHelper).
-- Conventions:
--   * WAL + foreign keys + FTS5; all timestamps are Unix epoch milliseconds.
--   * Audio stream URLs are NEVER stored for tracks. Only canonical metadata and provider remote IDs
--     (track_sources.remote_id) live in the database; stream locations are resolved at runtime.
--   * radio_stations.stream_url is the single explicit exception required by the radio contract
--     (04_ТЗ_Модуль_Радио: RadioStation.stream_url); station URLs are not track stream URLs.
--   * Secrets (VPN configs, tokens, keys) never belong in SQLite; use flutter_secure_storage.

CREATE TABLE IF NOT EXISTS schema_migrations (
    version INTEGER PRIMARY KEY,
    name TEXT NOT NULL,
    applied_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS tracks (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    artists_json TEXT NOT NULL,
    artists_text TEXT NOT NULL DEFAULT '',
    album TEXT,
    year INTEGER,
    track_number INTEGER,
    duration_ms INTEGER NOT NULL DEFAULT 0 CHECK (duration_ms >= 0),
    isrc TEXT,
    is_explicit INTEGER NOT NULL DEFAULT 0 CHECK (is_explicit IN (0, 1)),
    has_clean_version INTEGER NOT NULL DEFAULT 0 CHECK (has_clean_version IN (0, 1)),
    cover_url TEXT,
    local_cover_path TEXT,
    local_path TEXT CHECK (local_path IS NULL OR local_path NOT LIKE 'http%'),
    cache_status TEXT NOT NULL DEFAULT 'none' CHECK (cache_status IN ('none', 'metadata', 'cached', 'downloaded')),
    bitrate_kbps INTEGER,
    container TEXT,
    codec TEXT,
    cue_path TEXT,
    cue_track_number INTEGER,
    cue_index00_ms INTEGER,
    cue_index01_ms INTEGER,
    cue_end_ms INTEGER,
    cue_file_name TEXT,
    added_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_tracks_title ON tracks(title);
CREATE INDEX IF NOT EXISTS idx_tracks_isrc ON tracks(isrc);
CREATE INDEX IF NOT EXISTS idx_tracks_album ON tracks(album);
CREATE INDEX IF NOT EXISTS idx_tracks_added_at ON tracks(added_at_ms);

-- Provider remote IDs (YouTube video id, Deezer id, ...). Never direct media URLs.
CREATE TABLE IF NOT EXISTS track_sources (
    track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    source_id TEXT NOT NULL,
    remote_id TEXT NOT NULL CHECK (instr(remote_id, '://') = 0),
    quality_hint TEXT,
    PRIMARY KEY (track_id, source_id, remote_id)
);

CREATE INDEX IF NOT EXISTS idx_track_sources_remote ON track_sources(source_id, remote_id);

CREATE TABLE IF NOT EXISTS playlists (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    description TEXT,
    is_smart INTEGER NOT NULL DEFAULT 0 CHECK (is_smart IN (0, 1)),
    smart_rules_json TEXT,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS playlist_tracks (
    playlist_id TEXT NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
    track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    position INTEGER NOT NULL CHECK (position >= 0),
    added_at_ms INTEGER NOT NULL,
    PRIMARY KEY (playlist_id, position)
);

CREATE INDEX IF NOT EXISTS idx_playlist_tracks_track ON playlist_tracks(track_id);

CREATE TABLE IF NOT EXISTS favorites (
    track_id TEXT PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    created_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS play_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    track_id TEXT REFERENCES tracks(id) ON DELETE SET NULL,
    started_at_ms INTEGER NOT NULL,
    ms_played INTEGER NOT NULL DEFAULT 0,
    completed INTEGER NOT NULL DEFAULT 0 CHECK (completed IN (0, 1)),
    skipped_early INTEGER NOT NULL DEFAULT 0 CHECK (skipped_early IN (0, 1)),
    context TEXT NOT NULL DEFAULT 'library'
);

CREATE INDEX IF NOT EXISTS idx_play_history_started ON play_history(started_at_ms);
CREATE INDEX IF NOT EXISTS idx_play_history_track ON play_history(track_id);

CREATE TABLE IF NOT EXISTS taste_weights (
    entity_type TEXT NOT NULL CHECK (entity_type IN ('track', 'artist', 'genre', 'tag')),
    entity_key TEXT NOT NULL,
    weight REAL NOT NULL DEFAULT 0.0,
    updated_at_ms INTEGER NOT NULL,
    PRIMARY KEY (entity_type, entity_key)
);

CREATE TABLE IF NOT EXISTS eq_presets (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    bands_json TEXT NOT NULL,
    output_device_id TEXT,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

-- Explicit radio-contract exception: stations are streams by nature (04_ТЗ, RadioStation).
CREATE TABLE IF NOT EXISTS radio_stations (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    stream_url TEXT NOT NULL CHECK (stream_url LIKE 'http://%' OR stream_url LIKE 'https://%'),
    homepage TEXT,
    favicon_url TEXT,
    country_code TEXT NOT NULL,
    tags_json TEXT NOT NULL DEFAULT '[]',
    codec TEXT NOT NULL DEFAULT '',
    bitrate_kbps INTEGER NOT NULL DEFAULT 0 CHECK (bitrate_kbps >= 0),
    region_route TEXT NOT NULL DEFAULT 'Auto' CHECK (region_route IN ('DirectRF', 'ProxyEU', 'Auto')),
    is_custom INTEGER NOT NULL DEFAULT 0 CHECK (is_custom IN (0, 1)),
    is_favorite INTEGER NOT NULL DEFAULT 0 CHECK (is_favorite IN (0, 1)),
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS settings (
    key TEXT PRIMARY KEY,
    value_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS offline_action_queue (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    action_type TEXT NOT NULL,
    payload_json TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'running', 'done', 'failed')),
    attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    created_at_ms INTEGER NOT NULL,
    next_attempt_at_ms INTEGER NOT NULL DEFAULT 0,
    last_error TEXT
);

CREATE INDEX IF NOT EXISTS idx_offline_queue_status ON offline_action_queue(status, next_attempt_at_ms);

-- Full-text search over canonical tracks (FTS5 external content table).
CREATE VIRTUAL TABLE IF NOT EXISTS tracks_fts USING fts5(
    title,
    artists_text,
    album,
    content='tracks',
    content_rowid='rowid',
    tokenize='unicode61 remove_diacritics 2'
);

CREATE TRIGGER IF NOT EXISTS tracks_ai AFTER INSERT ON tracks BEGIN
    INSERT INTO tracks_fts(rowid, title, artists_text, album)
    VALUES (new.rowid, new.title, new.artists_text, new.album);
END;

CREATE TRIGGER IF NOT EXISTS tracks_ad AFTER DELETE ON tracks BEGIN
    INSERT INTO tracks_fts(tracks_fts, rowid, title, artists_text, album)
    VALUES ('delete', old.rowid, old.title, old.artists_text, old.album);
END;

CREATE TRIGGER IF NOT EXISTS tracks_au AFTER UPDATE ON tracks BEGIN
    INSERT INTO tracks_fts(tracks_fts, rowid, title, artists_text, album)
    VALUES ('delete', old.rowid, old.title, old.artists_text, old.album);
    INSERT INTO tracks_fts(rowid, title, artists_text, album)
    VALUES (new.rowid, new.title, new.artists_text, new.album);
END;

INSERT OR REPLACE INTO schema_migrations(version, name, applied_at_ms) VALUES (1, '0001_initial.sql', 1798477575835);
PRAGMA user_version = 1;
